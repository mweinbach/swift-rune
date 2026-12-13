// window/surface/damage/diff/{fast,flat_rect}.rs
//
// A flat opaque area of unchanged style has the same pixels even when its
// outer box has changed. Keep its interior out of damage without moving
// either primitive across a painter-order anchor.
extension FrameDamage {
    struct SymmetricPair: Sendable {
        let oldIndex, newIndex: Int
        let oldHash, newHash: UInt64
        let interior: PixelRect
    }

    /// Flat opaque pairing is only valid within unchanged pointwise layers
    /// with normal blending and no opacity mask or rounded clip.
    static func middleLayersSafe(
        prefix: ArraySlice<RenderInstance>, old: ArraySlice<RenderInstance>,
        new: ArraySlice<RenderInstance>
    ) -> Bool {
        func safe(_ q: RenderInstance) -> Bool {
            layerInPlace(q) && (q.params.w == 0 || q.params.w == 1) &&
                q.fill.w == 1 && q.fade == .zero && q.params.x == 0
        }
        var depth = 0
        var unsafeDepth: Int?
        for q in prefix {
            if q.params.y == KIND_LAYER {
                if unsafeDepth == nil && !safe(q) {
                    unsafeDepth = depth
                }
                depth += 1
            } else if q.params.y == KIND_LAYER_END {
                guard depth > 0 else { return false }
                depth -= 1
                if unsafeDepth == depth { unsafeDepth = nil }
            }
        }
        guard unsafeDepth == nil else { return false }
        func exitDepth(_ slice: ArraySlice<RenderInstance>) -> Int? {
            var level = depth
            for q in slice {
                if q.params.y == KIND_LAYER {
                    guard safe(q) else { return nil }
                    level += 1
                } else if q.params.y == KIND_LAYER_END {
                    guard level > 0 else { return nil }
                    level -= 1
                }
            }
            return level
        }
        guard let end = exitDepth(old) else { return false }
        return end == exitDepth(new)
    }

    private struct Candidate {
        let index: Int
        let hash: UInt64
    }

    /// Match only unambiguous old/new candidates within a contiguous gap.
    /// The bounded scratch is independent of scene size.
    private static func pairGap(
        old: [RenderInstance], new: [RenderInstance],
        oldGap: Range<Int>, newGap: Range<Int>, size: (UInt32, UInt32),
        oldKey: (Int) -> UInt64?, newKey: (Int) -> UInt64?, pairs: inout [SymmetricPair]
    ) {
        guard !oldGap.isEmpty, !newGap.isEmpty, pairs.count < maxRects else { return }
        let limit = 16
        withUnsafeTemporaryAllocation(of: Candidate.self, capacity: 2 * limit) { candidates in
            var oldCount = 0, newCount = 0
            for i in oldGap where flatOpaque(old[i]) {
                guard let h = oldKey(i), !pairs.contains(where: { $0.oldHash == h }),
                      !candidates[..<oldCount].contains(where: { $0.hash == h }) else { continue }
                candidates[oldCount] = Candidate(index: i, hash: h)
                oldCount += 1
                if oldCount == limit { break }
            }
            guard oldCount > 0 else { return }
            for j in newGap where flatOpaque(new[j]) {
                guard let h = newKey(j), !pairs.contains(where: { $0.newHash == h }),
                      !candidates[limit..<(limit+newCount)].contains(where: { $0.hash == h }) else { continue }
                candidates[limit+newCount] = Candidate(index: j, hash: h)
                newCount += 1
                if newCount == limit { break }
            }
            var next = 0
            for a in 0..<oldCount {
                if pairs.count >= maxRects || next == newCount { break }
                let before = candidates[a]
                var best: (slot: Int, area: UInt64, interior: PixelRect)?
                for b in next..<newCount {
                    let after = candidates[limit+b]
                    if let last = pairs.last, before.index <= last.oldIndex || after.index <= last.newIndex { continue }
                    guard let common = sharedOpaqueInterior(old[before.index], new[after.index], size: size) else { continue }
                    let area = area64(common)
                    if best == nil || area > best!.area { best = (b, area, common) }
                }
                if let best {
                    next = best.slot + 1
                    let after = candidates[limit + best.slot]
                    pairs.append(SymmetricPair(oldIndex: before.index, newIndex: after.index,
                                               oldHash: before.hash, newHash: after.hash, interior: best.interior))
                }
            }
        }
    }

    static func collectGapPairs(
        _ old: [RenderInstance], _ new: [RenderInstance], start: Int, size: (UInt32, UInt32),
        oldHashes: [UInt64], newHashes: [UInt64], counts: [UInt64: (Int32, Int)],
        oldGap: Range<Int>, newGap: Range<Int>, pairs: inout [SymmetricPair]
    ) {
        guard !oldGap.isEmpty && !newGap.isEmpty else { return }
        func collect(_ a: Range<Int>, _ b: Range<Int>) {
            pairGap(old: old, new: new,
                    oldGap: (start + a.lowerBound)..<(start + a.upperBound),
                    newGap: (start + b.lowerBound)..<(start + b.upperBound), size: size,
                    oldKey: { i in
                        let h = oldHashes[i-start]
                        return counts[h]?.0 == 1 && !newHashes.contains(h) ? h : nil
                    }, newKey: { j in
                        let h = newHashes[j-start]
                        return counts[h]?.0 == -1 && !oldHashes.contains(h) ? h : nil
                    }, pairs: &pairs)
        }
        // Identical anchors still split equal-position gaps if another copy
        // elsewhere in the stream leaves their overall hash count nonzero.
        if oldHashes.count == newHashes.count, oldGap == newGap {
            var from = oldGap.lowerBound
            for k in oldGap where oldHashes[k] == newHashes[k] && instancesBitEqual(old[start+k], new[start+k]) {
                if from < k { collect(from..<k, from..<k) }
                from = k+1
            }
            if from < oldGap.upperBound { collect(from..<oldGap.upperBound, from..<oldGap.upperBound) }
        } else {
            collect(oldGap, newGap)
        }
    }

    static func collectRunPairs(
        _ old: [RenderInstance], _ new: [RenderInstance], diffs: [Int], size: (UInt32, UInt32),
        oldKey: (Int) -> UInt64?, newKey: (Int) -> UInt64?, pairs: inout [SymmetricPair]
    ) {
        var start = 0
        while start < diffs.count && pairs.count < maxRects {
            var end = start + 1
            while end < diffs.count && diffs[end] == diffs[end-1]+1 { end += 1 }
            let lower = diffs[start], range = lower..<(diffs[end-1]+1)
            pairGap(old: old, new: new, oldGap: range, newGap: range, size: size,
                    oldKey: { oldKey(start + ($0-lower)) }, newKey: { newKey(start + ($0-lower)) },
                    pairs: &pairs)
            start = end
        }
    }

    static func hashCount(_ list: [(UInt64, Int)], _ key: UInt64) -> Int {
        var low = 0, high = list.count
        while low < high {
            let mid = low + (high-low)/2
            if list[mid].0 < key { low = mid+1 } else { high = mid }
        }
        var stop = low
        while stop < list.count, list[stop].0 == key { stop += 1 }
        return stop-low
    }

    static func emitSymmetricEdges(_ old: [RenderInstance], _ new: [RenderInstance], size: (UInt32, UInt32),
                                   scratch s: inout FrameDamageScratch, sparse: Bool) {
        if sparse { s.each.removeAll(keepingCapacity: true) }
        for pair in s.symPairs {
            if let bounds = instanceBounds(old[pair.oldIndex], size: size) {
                difference(bounds, pair.interior) { s.each.append($0) }
            }
            if let bounds = instanceBounds(new[pair.newIndex], size: size) {
                difference(bounds, pair.interior) { s.each.append($0) }
            }
            addHole(pair.interior, to: &s.symHoles)
        }
        if sparse {
            for i in s.diffs {
                if !s.symPairs.contains(where: { $0.oldIndex == i }),
                   let r = instanceBounds(old[i], size: size) { s.each.append(r) }
                if !s.symPairs.contains(where: { $0.newIndex == i }),
                   let r = instanceBounds(new[i], size: size) { s.each.append(r) }
            }
        }
    }
}

// crates/rune/src/window/surface/damage/diff/many_flat.rs
extension FrameDamage {
    struct ManyPair {
        let oldIndex, newIndex: Int
        let interior: PixelRect
        let identical: Bool
    }

    /// Split an otherwise dense edit at a few large, uniquely styled opaque
    /// panels. Their interiors subtract damage from the panels alone, never
    /// from other content drawn above them.
    static func manyFlatPairs(_ old: ArraySlice<RenderInstance>, _ new: ArraySlice<RenderInstance>,
                              prefix: ArraySlice<RenderInstance>, size: (UInt32, UInt32)) -> [ManyPair] {
        struct Panel {
            let index, layer: Int
            var repeated = false
        }
        func collect(_ stream: ArraySlice<RenderInstance>) -> [UInt64: Panel] {
            var result = [UInt64: Panel]()
            var layer = 0
            for i in stream.indices {
                let q = stream[i]
                if q.params.y == KIND_LAYER || q.params.y == KIND_LAYER_END { layer += 1; continue }
                guard q.params.y == KIND_RECT, q.rect.z * q.rect.w >= 4096, flatOpaque(q),
                      let bounds = instanceBounds(q, size: size), area64(bounds) >= 4096 else { continue }
                let key = ScrollDamage.flatStyleHash(q)
                if result[key] != nil { result[key]?.repeated = true }
                else if result.count < 32 { result[key] = Panel(index: i, layer: layer) }
            }
            return result
        }
        let a = collect(old)
        guard !a.isEmpty else { return [] }
        let b = collect(new)
        guard !b.isEmpty, middleLayersSafe(prefix: prefix, old: old, new: new) else { return [] }
        func isLayer(_ q: RenderInstance) -> Bool { q.params.y == KIND_LAYER || q.params.y == KIND_LAYER_END }
        guard old.lazy.filter(isLayer).elementsEqual(new.lazy.filter(isLayer), by: instancesBitEqual) else {
            return []
        }
        var candidates = [ManyPair]()
        for (key, left) in a where !left.repeated {
            guard let right = b[key], !right.repeated, right.layer == left.layer else { continue }
            let i = left.index, j = right.index
            guard sameFlatStyle(old[i], new[j]) else { continue }
            let identical = instancesBitEqual(old[i], new[j])
            if identical && old.count == new.count && i - old.startIndex == j - new.startIndex { continue }
            guard let common = sharedOpaqueInterior(old[i], new[j], size: size), area64(common) >= 4096
            else { continue }
            candidates.append(ManyPair(oldIndex: i, newIndex: j, interior: common, identical: identical))
        }
        candidates.sort {
            let x = area64($0.interior), y = area64($1.interior)
            return x == y ? $0.oldIndex < $1.oldIndex : x > y
        }
        var selected = [ManyPair]()
        for pair in candidates {
            if selected.allSatisfy({ ($0.oldIndex < pair.oldIndex) == ($0.newIndex < pair.newIndex) }) {
                selected.append(pair)
                if selected.count == 8 { break }
            }
        }
        return selected.sorted { $0.oldIndex < $1.oldIndex }
    }
}
