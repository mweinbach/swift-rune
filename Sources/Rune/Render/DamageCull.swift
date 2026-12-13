import Foundation

/// Retained redraws use half-open integer edges until a driver needs XYWH.
/// Every isolated scope is an indivisible painter-order unit.
enum DamageCull {
    typealias Edges = SIMD4<Int32>
    typealias Size = (UInt32, UInt32)
    struct Unit: Equatable, Sendable {
        var range: Range<Int>
        var bounds: Edges
    }

    @inline(__always)
    static func empty(_ b: Edges) -> Bool { b.z <= b.x || b.w <= b.y }

    @inline(__always)
    static func union(_ a: Edges, _ b: Edges) -> Edges {
        if empty(a) { return b }
        if empty(b) { return a }
        return Edges(min(a.x, b.x), min(a.y, b.y), max(a.z, b.z), max(a.w, b.w))
    }

    @inline(__always)
    static func contains(_ a: Edges, _ b: Edges) -> Bool {
        a.x <= b.x && a.y <= b.y && a.z >= b.z && a.w >= b.w
    }

    @inline(__always)
    static func intersects(_ a: Edges, _ b: Edges) -> Bool {
        !empty(a) && !empty(b) && a.x < b.z && a.y < b.w && b.x < a.z && b.y < a.w
    }

    @inline(__always)
    static func reaches(_ a: Edges, _ b: Edges) -> Bool {
        a.x <= b.z && a.y <= b.w && b.x <= a.z && b.y <= a.w
    }

    static func area(_ b: Edges) -> UInt64 {
        guard !empty(b) else { return 0 }
        return UInt64(Int64(b.z) - Int64(b.x)) * UInt64(Int64(b.w) - Int64(b.y))
    }

    static func edges(_ r: SIMD4<UInt32>) -> Edges {
        Edges(Int32(clamping: r.x), Int32(clamping: r.y), Int32(clamping: UInt64(r.x) + UInt64(r.z)),
              Int32(clamping: UInt64(r.y) + UInt64(r.w)))
    }

    static func xywh(_ r: Edges) -> SIMD4<UInt32> {
        SIMD4(UInt32(clamping: r.x), UInt32(clamping: r.y),
              UInt32(clamping: Int64(r.z) - Int64(r.x)), UInt32(clamping: Int64(r.w) - Int64(r.y)))
    }

    /// A non-finite footprint must force the conservative redraw path.
    static func paddedEdges(_ edges: SIMD4<Float>, pad: Float, size: Size) -> Edges? {
        guard pad >= 0, pad.isFinite, edges.x.isFinite, edges.y.isFinite, edges.z.isFinite,
              edges.w.isFinite else { return nil }
        guard edges.z > edges.x && edges.w > edges.y else { return .zero }
        let w = Int32(clamping: size.0), h = Int32(clamping: size.1)
        func pixel(_ x: Float, _ limit: Int32) -> Int32 {
            if x <= 0 { return 0 }
            if x >= Float(limit) { return limit }
            return Int32(x)
        }
        let r = Edges(pixel(floorf(edges.x - pad), w), pixel(floorf(edges.y - pad), h),
                      pixel(ceilf(edges.z + pad), w), pixel(ceilf(edges.w + pad), h))
        return empty(r) ? .zero : r
    }

    static func effectBounds(_ item: RenderInstance, size: Size) -> Edges {
        guard let b = item.damageQuadBounds(), b.z > b.x, b.w > b.y else { return .zero }
        let clip = item.clip
        let r = SIMD4(max(b.x, clip.x) - 1, max(b.y, clip.y) - 1, min(b.z, clip.z) + 1, min(b.w, clip.w) + 1)
        return paddedEdges(r, pad: 0, size: size) ?? .zero
    }

    static func bounds(_ item: RenderInstance, size: Size) -> Edges {
        switch item.primitiveKind {
        case .effect, .backdropBlur: return effectBounds(item, size: size)
        case .layerEnd: return .zero
        default: return item.pixelBounds(width: Int32(clamping: size.0), height: Int32(clamping: size.1))
        }
    }

    static func patchedBounds(_ instances: [RenderInstance], at index: Int, size: Size) -> Edges {
        guard instances.indices.contains(index) else { return .zero }
        let item = instances[index]
        var r = item.pixelBounds(width: Int32(clamping: size.0), height: Int32(clamping: size.1))
        guard item.primitiveKind == .layer else { return r }
        var depth = 1
        for child in instances[(index + 1)...] {
            r = union(r, bounds(child, size: size))
            if child.primitiveKind == .layer { depth += 1 }
            if child.primitiveKind == .layerEnd {
                depth -= 1
                if depth == 0 { break }
            }
        }
        if item.clip != NO_CLIP, !empty(r), let c = paddedEdges(item.clip, pad: 0, size: size) {
            r = Edges(max(c.x, r.x), max(c.y, r.y), min(c.z, r.z), min(c.w, r.w))
        }
        return empty(r) ? .zero : r
    }

    private static func near(_ a: Edges, _ b: Edges) -> Bool {
        Int64(a.x) <= Int64(b.z) + 8 && Int64(b.x) <= Int64(a.z) + 8 &&
            Int64(a.y) <= Int64(b.w) + 8 && Int64(b.y) <= Int64(a.w) + 8
    }

    private static func take(_ rects: inout [Edges], _ index: Int) -> Edges {
        rects.swapAt(index, rects.count - 1)
        return rects.removeLast()
    }

    /// Grid-binning limits the cubic search to 64 candidates, independent of
    /// a producer's damage count. Midpoints are represented exactly at 2×.
    private static func prebin(_ rects: inout [Edges]) {
        guard let first = rects.first else { return }
        let bounds = rects.dropFirst().reduce(first, union)
        func bin(_ lo: Int32, _ hi: Int32, _ start: Int32, _ end: Int32) -> Int {
            let twice = 2 * (Int64(end) - Int64(start))
            guard twice > 0 else { return 0 }
            let offset = Int64(lo) + Int64(hi) - 2 * Int64(start)
            return Int(min(7, offset * 8 / twice))
        }
        var buckets = [Edges](repeating: .zero, count: 64)
        for r in rects {
            let n = bin(r.y, r.w, bounds.y, bounds.w) * 8 + bin(r.x, r.z, bounds.x, bounds.z)
            buckets[n] = union(buckets[n], r)
        }
        rects = buckets.filter { !empty($0) }
    }

    // The inline gather and the overflow path share exactly the same pair
    // ranking, including the signed overlap cost when one rect covers another.
    private static func reduce(_ rects: UnsafeMutableBufferPointer<Edges>, count: Int, limit: Int) -> Int {
        guard count > limit else { return count }
        return withUnsafeTemporaryAllocation(of: UInt64.self, capacity: 64) { areas in
            var length = count
            while length > limit {
                for i in 0..<length { areas[i] = area(rects[i]) }
                var best: (Int, UInt64, UInt64) = (.max, .max, .max)
                var first = 0, second = 1
                for a in 0..<length {
                    for b in (a + 1)..<length {
                        let total = area(union(rects[a], rects[b]))
                        let (waste, borrow) = (total - areas[a]).subtractingReportingOverflow(areas[b])
                        let cost = (borrow ? 0 : 1, waste, total)
                        if cost < best { best = cost; first = a; second = b }
                    }
                }
                let combined = union(rects[first], rects[second])
                length -= 1
                rects[second] = rects[length]
                length -= 1
                rects[first] = rects[length]
                var write = 0
                for i in 0..<length where !contains(combined, rects[i]) {
                    rects[write] = rects[i]
                    write += 1
                }
                rects[write] = combined
                length = write + 1
            }
            return length
        }
    }

    static func mergeMinWaste(_ rects: inout [Edges], limit: Int) {
        guard limit > 0 else { rects.removeAll(); return }
        rects.removeAll(where: empty)
        guard rects.count > limit else { return }
        if rects.count > 64 { prebin(&rects) }
        let kept = rects.withUnsafeMutableBufferPointer { reduce($0, count: $0.count, limit: limit) }
        rects.removeLast(rects.count - kept)
    }

    /// The usual loop/cycle patch has at most a few independent bounds. Keep
    /// those candidates on the stack, allocating only the final scissor list.
    /// If a long stream spills, continue from its prefix without rereading it.
    static func gather<S: Sequence>(_ bounds: S, size: Size) -> [Edges] where S.Element == Edges {
        let w = Int64(Int32(clamping: size.0)), h = Int64(Int32(clamping: size.1))
        guard w > 0, h > 0 else { return [] }
        func padded(_ b: Edges) -> Edges {
            guard !empty(b) else { return .zero }
            return Edges(Int32(max(0, Int64(b.x) - 2)), Int32(max(0, Int64(b.y) - 2)),
                         Int32(min(w, Int64(b.z) + 2)), Int32(min(h, Int64(b.w) + 2)))
        }
        return withUnsafeTemporaryAllocation(of: Edges.self, capacity: 64) { inline in
            var iterator = bounds.makeIterator()
            var count = 0
            while let next = iterator.next() {
                var r = padded(next)
                if empty(r) { continue }
                while let i = (0..<count).first(where: { near(inline[$0], r) }) {
                    r = union(r, inline[i])
                    count -= 1
                    inline[i] = inline[count]
                }
                if count == inline.count {
                    var spill = Array(inline)
                    spill.append(r)
                    while let remaining = iterator.next() {
                        var b = padded(remaining)
                        if empty(b) { continue }
                        while let index = spill.firstIndex(where: { near($0, b) }) {
                            b = union(b, take(&spill, index))
                        }
                        spill.append(b)
                    }
                    mergeMinWaste(&spill, limit: FrameDamage.maxRects)
                    return spill
                }
                inline[count] = r
                count += 1
            }
            let kept = reduce(inline, count: count, limit: FrameDamage.maxRects)
            return Array(inline.prefix(kept))
        }
    }

    /// Plain integer clips can be restored directly on a damage draw. Additive,
    /// transformed and filtered parents are collapsed before reaching a child.
    static func plainInline(_ item: RenderInstance) -> Bool {
        let c = item.clip
        guard item.primitiveKind == .layer, item.params.x == 0, item.params.w == 0,
              item.fill.w == 1, item.radii.w == 0, item.fade == .zero,
              item.layerTransform == nil, layerBlurSigma(item.params.z) == 0,
              c.z > c.x, c.w > c.y else { return false }
        return CpuBootBin.Bins.isScissorClip(c, fade: item.fade)
    }

    static func intersection(_ a: Edges, _ b: Edges) -> Edges {
        Edges(max(a.x, b.x), max(a.y, b.y), min(a.z, b.z), min(a.w, b.w))
    }

    static func inlineScissor(_ clip: SIMD4<Float>, origin: SIMD2<Float>, size: Size, parent: Edges?) -> Edges? {
        guard origin.x.isFinite, origin.y.isFinite else { return nil }
        let local = clip - SIMD4(origin.x, origin.y, origin.x, origin.y)
        guard let bounds = paddedEdges(local, pad: 0, size: size) else { return nil }
        let result = parent.map { intersection(bounds, $0) } ?? bounds
        return empty(result) ? nil : result
    }

    static func buildUnits(_ instances: [RenderInstance], size: Size,
                           into units: inout [Unit]) throws(LoopDamageDecline) {
        units.removeAll(keepingCapacity: true)
        let balanced = withUnsafeTemporaryAllocation(of: Int.self, capacity: 64) { stack in
            var open = 0
            var spill: [Int] = []
            func pop() -> Int? {
                if let value = spill.popLast() { return value }
                guard open > 0 else { return nil }
                open -= 1
                return stack[open]
            }
            var index = 0
            while index < instances.count {
                var start = index
                let item = instances[index]
                if item.primitiveKind == .layer {
                    if plainInline(item) {
                        if open < stack.count { stack[open] = units.count; open += 1 }
                        else { spill.append(units.count) }
                        units.append(Unit(range: index..<(index + 1), bounds: .zero))
                        index += 1
                        continue
                    }
                    // A blend child makes the enclosing plain layer an
                    // isolated group. Include its earlier siblings too.
                    if !item.layerBlendMode.isNormal, let parent = pop() {
                        start = units[parent].range.lowerBound
                        units.removeLast(units.count - parent)
                        index = start
                    }
                    var depth = 0, edges = Edges.zero
                    repeat {
                        guard index < instances.count else { return false }
                        let child = instances[index]
                        edges = union(edges, bounds(child, size: size))
                        switch child.primitiveKind {
                        case .layer: depth += 1
                        case .layerEnd: depth -= 1
                        default: break
                        }
                        index += 1
                    } while depth > 0
                    units.append(Unit(range: start..<index, bounds: edges))
                } else {
                    if item.primitiveKind == .layerEnd && pop() == nil { return false }
                    index += 1
                    units.append(Unit(range: start..<index, bounds: bounds(item, size: size)))
                }
            }
            return open == 0 && spill.isEmpty
        }
        if !balanced {
            units.removeAll(keepingCapacity: true)
            throw LoopDamageDecline("open layer")
        }
    }

    /// A custom effect that samples the backdrop can be presented as a
    /// partial update only if its entire contribution is in one presented rect.
    static func backdropEffectsFitPresent(_ effects: [(Int, RenderInstance)], rects: [Edges], size: Size) -> Bool {
        guard !rects.isEmpty, size.0 > 0, size.1 > 0 else { return false }
        var found = false
        for (_, item) in effects where item.primitiveKind == .effect && item.params.x != 0 {
            found = true
            let b = effectBounds(item, size: size)
            if !empty(b) && !rects.contains(where: { contains($0, b) }) { return false }
        }
        return found
    }
}

enum DamagePresentBaseline: Sendable {
    case stale, staleHooked, clean, cleanHooked
    mutating func beginFrame() { self = (self == .clean || self == .cleanHooked) ? .clean : .stale }
    mutating func markHooked() { self = (self == .clean || self == .cleanHooked) ? .cleanHooked : .staleHooked }
    var canPresentPartial: Bool { self == .cleanHooked }
    mutating func finishFrame(drawn: Bool, cleanEffect: Bool) {
        self = drawn || (cleanEffect && (self == .cleanHooked || self == .staleHooked)) ? .clean : .stale
    }
}
