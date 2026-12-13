import Foundation

extension FrameDamageScratch {
    /// A short animation burst must not permanently size the window's
    /// working set. Release only after 64 consecutive much smaller frames.
    mutating func recordUsage(_ used: Int) {
        let capacity = max(counts.capacity, oldHashes.capacity, newHashes.capacity, each.capacity)
        guard used <= Int.max / 4, capacity > max(2_048, 4 * used) else {
            smallPeak = 0
            smallFrames = 0
            return
        }
        smallPeak = max(smallPeak, used)
        smallFrames += 1
        guard smallFrames >= 64 else { return }
        let target = max(1_024, 2 * smallPeak)
        counts = Dictionary(minimumCapacity: target)
        oldHashes = []
        newHashes = []
        each = []
        oldHashes.reserveCapacity(target)
        newHashes.reserveCapacity(target)
        each.reserveCapacity(target)
        smallPeak = 0
        smallFrames = 0
    }

    /// Read at most MANY+1 unmatched old entries ahead. Later matches
    /// against a negative count cancel provisional additions.
    mutating func pushOld(_ instance: RenderInstance, index: Int, hasLayer: inout Bool,
                          matched: inout Int, added: inout Int) {
        if instance.params.y == KIND_LAYER || instance.params.y == KIND_LAYER_END { hasLayer = true }
        let hash = FrameDamage.instanceHash(instance)
        oldHashes.append(hash)
        var entry = counts[hash] ?? (0, index)
        if entry.0 < 0 {
            added -= 1
            matched += 1
        } else if entry.0 == 0 {
            entry.1 = index
        }
        entry.0 += 1
        counts[hash] = entry
    }
}

extension FrameDamage {
    static let fastBlock = 64
    static let fastStackMax = 16

    /// Exact byte comparison also distinguishes signed zero and different
    /// NaN payloads. RenderInstance's packed GPU ABI has no padding.
    @inline(__always)
    static func sameBlock(_ a: [RenderInstance], _ i: Int, _ b: [RenderInstance], _ j: Int, count: Int) -> Bool {
        if count == 0 { return true }
        return a.withUnsafeBufferPointer { lhs in
            b.withUnsafeBufferPointer { rhs in
                memcmp(lhs.baseAddress! + i, rhs.baseAddress! + j, count * MemoryLayout<RenderInstance>.stride) == 0
            }
        }
    }

    /// The renderer may supply a prefix already proved byte-equal by its
    /// upload planner. A digest or a count alone is insufficient evidence.
    static func trimCommonEdges(_ old: [RenderInstance], _ new: [RenderInstance],
                                skipPrefix: Int) -> (prefix: Int, suffix: Int) {
        let shared = min(old.count, new.count)
        var start = min(shared, max(0, skipPrefix))
        assert(sameBlock(old, 0, new, 0, count: start), "Incorrect instance prefix proof")
        while start + fastBlock <= shared, sameBlock(old, start, new, start, count: fastBlock) {
            start += fastBlock
        }
        while start < shared, instancesBitEqual(old[start], new[start]) { start += 1 }
        var end = 0
        while end + fastBlock <= shared - start {
            let next = end + fastBlock
            guard sameBlock(old, old.count - next, new, new.count - next, count: fastBlock) else { break }
            end = next
        }
        while end < shared - start, instancesBitEqual(old[old.count - end - 1], new[new.count - end - 1]) {
            end += 1
        }
        return (start, end)
    }

    static func finishRects(_ each: [PixelRect], size: (UInt32, UInt32)) -> [PixelRect] {
        if each.count <= 256 { return gatherRects(each) }
        var grid = Grid(size: size)
        for r in each { grid.insert(r) }
        return grid.merged()
    }

    /// A sparse edit at either end of a large stream should hash only
    /// the changed records. A balanced hash in the changed subset may
    /// have moved in z order, so delegate such cases to the general diff.
    private static func sparseDiff(old: [RenderInstance], new: [RenderInstance], range: Range<Int>,
                                   size: (UInt32, UInt32), scratch s: inout FrameDamageScratch) -> Bool {
        s.diffs.removeAll(keepingCapacity: true)
        var offset = range.lowerBound
        while offset < range.upperBound {
            let end = min(offset + fastBlock, range.upperBound)
            if !sameBlock(old, offset, new, offset, count: end - offset) {
                for i in offset..<end where !instancesBitEqual(old[i], new[i]) {
                    if s.diffs.count >= manyLimit - 1 { return false }
                    let a = old[i].params.y, b = new[i].params.y
                    if a == KIND_LAYER || a == KIND_LAYER_END || b == KIND_LAYER || b == KIND_LAYER_END {
                        return false
                    }
                    s.diffs.append(i)
                }
            }
            offset = end
        }
        s.each.removeAll(keepingCapacity: true)
        let m = s.diffs.count
        if m == 0 { return true }
        // Changed layer markers already caused the sparse scan to bail out.
        // Aligned opaque layers can preserve a resized box's interior.
        let allowSymmetry = s.diffs.contains { flatOpaque(old[$0]) }
            && s.diffs.contains { flatOpaque(new[$0]) }
            && middleLayersSafe(prefix: old[..<range.lowerBound], old: old[range], new: new[range])
        // A duplicate in another, unchanged scope disqualifies a candidate.
        func absent(_ q: RenderInstance, in other: [RenderInstance]) -> Bool {
            !other[range].contains { $0.params.y == q.params.y && $0.rect == q.rect && instancesBitEqual($0, q) }
        }
        if m <= fastStackMax {
            return withUnsafeTemporaryAllocation(of: UInt64.self, capacity: fastStackMax * 2) { hashes in
                for (i, idx) in s.diffs.enumerated() {
                    hashes[i] = instanceHash(old[idx])
                    hashes[i + m] = instanceHash(new[idx])
                }
                for i in 0..<m {
                    let h = hashes[i]
                    var oldCount = 0, newCount = 0
                    for j in 0..<m {
                        if hashes[j] == h { oldCount += 1 }
                        if hashes[j + m] == h { newCount += 1 }
                    }
                    if oldCount == newCount { return false }
                }
                if allowSymmetry {
                    func unique(_ index: Int, from start: Int) -> UInt64? {
                        let h = hashes[start+index]
                        for k in 0..<(m*2) where k != start+index && hashes[k] == h { return nil }
                        let slot = s.diffs[index]
                        let valid = start == 0 ? absent(old[slot], in: new) : absent(new[slot], in: old)
                        return valid ? h : nil
                    }
                    collectRunPairs(old, new, diffs: s.diffs, size: size,
                                    oldKey: { unique($0, from: 0) },
                                    newKey: { unique($0, from: m) }, pairs: &s.symPairs)
                    if !s.symPairs.isEmpty {
                        emitSymmetricEdges(old, new, size: size, scratch: &s, sparse: true)
                        return true
                    }
                }
                for i in 0..<(2 * m) where !hashes[..<i].contains(hashes[i]) {
                    let index = s.diffs[i % m]
                    if let r = instanceBounds(i < m ? old[index] : new[index], size: size) { s.each.append(r) }
                }
                return true
            }
        }
        s.fastOld.removeAll(keepingCapacity: true)
        s.fastNew.removeAll(keepingCapacity: true)
        for i in s.diffs {
            s.fastOld.append((instanceHash(old[i]), i))
            s.fastNew.append((instanceHash(new[i]), i))
        }
        s.fastOld.sort { $0.0 < $1.0 }
        s.fastNew.sort { $0.0 < $1.0 }
        var oi = 0, ni = 0
        while oi < m || ni < m {
            let h = min(oi < m ? s.fastOld[oi].0 : .max, ni < m ? s.fastNew[ni].0 : .max)
            let o = oi, n = ni
            while oi < m, s.fastOld[oi].0 == h { oi += 1 }
            while ni < m, s.fastNew[ni].0 == h { ni += 1 }
            guard oi - o != ni - n else { return false }
            let instance = oi > o ? old[s.fastOld[o].1] : new[s.fastNew[n].1]
            if let r = instanceBounds(instance, size: size) { s.each.append(r) }
        }
        if allowSymmetry {
            // Both sorted lists index the original sparse slots. A candidate
            // must occur exactly once and must be absent on the other side.
            let a = s.fastOld, b = s.fastNew, slots = s.diffs
            collectRunPairs(old, new, diffs: slots, size: size,
                            oldKey: { k in
                                let h = instanceHash(old[slots[k]])
                                return hashCount(a,h) == 1 && hashCount(b,h) == 0 && absent(old[slots[k]], in: new) ? h : nil
                            }, newKey: { k in
                                let h = instanceHash(new[slots[k]])
                                return hashCount(b,h) == 1 && hashCount(a,h) == 0 && absent(new[slots[k]], in: old) ? h : nil
                            }, pairs: &s.symPairs)
            if !s.symPairs.isEmpty { emitSymmetricEdges(old, new, size: size, scratch: &s, sparse: true) }
        }
        return true
    }

    /// Keep raw equality separate from an empty result after occlusion.
    /// Only the former allows an atlas change to invalidate identical glyphs.
    static func changedWithOcclusion(old: [RenderInstance], new: [RenderInstance], size: (UInt32, UInt32),
                                     scratch s: inout FrameDamageScratch, allowOcclusion: Bool,
                                     skipPrefix: Int = 0, allowFast: Bool = true) ->
        (area: FrameDamageArea, rawUnchanged: Bool) {
        let (start, end) = trimCommonEdges(old, new, skipPrefix: skipPrefix)
        let oldCount = old.count - end - start
        let newCount = new.count - end - start
        var used = 0
        defer { s.recordUsage(used) }
        s.symHoles.removeAll(keepingCapacity: true)
        s.symPairs.removeAll(keepingCapacity: true)
        if oldCount == 0 && newCount == 0 { return (.rects([]), true) }

        func finish() -> (FrameDamageArea, Bool) {
            used = max(used, s.each.count)
            if s.each.isEmpty { return (.rects([]), true) }
            let rects = finishRects(&s.each, holes: s.symHoles, size: size)
            guard allowOcclusion, end > 0, !rects.isEmpty else { return (.rects(rects), false) }
            collectSuffixOccluders(old, new, start: start, end: end, size: size, out: &s.suffixOccluders)
            return (.rects(subtractOccluders(rects, s.suffixOccluders, scratch: &s.subtraction)), false)
        }
        func union(_ fallback: FrameDamageArea) -> (FrameDamageArea, Bool) {
            (middleUnion(old, new, start: start, end: end, size: size, scratch: &s,
                         fallback: fallback, allowOcclusion: allowOcclusion), false)
        }

        if allowFast, oldCount == newCount,
           sparseDiff(old: old, new: new, range: start..<(start + oldCount), size: size, scratch: &s) {
            used = s.diffs.count
            return finish()
        }
        if abs(oldCount - newCount) > manyLimit { return union(.many) }

        s.counts.removeAll(keepingCapacity: true)
        s.oldHashes.removeAll(keepingCapacity: true)
        s.newHashes.removeAll(keepingCapacity: true)
        var matched = 0, added = 0
        let maxAdded = manyLimit - max(0, oldCount - newCount)
        var hasLayer = false
        for i in 0..<newCount {
            while s.oldHashes.count < min(oldCount, matched + manyLimit + 1) {
                let j = s.oldHashes.count
                s.pushOld(old[start + j], index: j, hasLayer: &hasLayer, matched: &matched, added: &added)
            }
            let instance = new[start + i]
            if instance.params.y == KIND_LAYER || instance.params.y == KIND_LAYER_END { hasLayer = true }
            let hash = instanceHash(instance)
            var entry = s.counts[hash] ?? (0, oldCount + i)
            if entry.0 > 0 {
                matched += 1
            } else {
                added += 1
                if added > maxAdded {
                    used = max(s.counts.count, s.oldHashes.count, s.newHashes.count)
                    return union(.many)
                }
                if entry.0 == 0 { entry.1 = oldCount + i }
            }
            entry.0 -= 1
            s.counts[hash] = entry
            s.newHashes.append(hash)
        }
        while s.oldHashes.count < oldCount {
            let j = s.oldHashes.count
            s.pushOld(old[start + j], index: j, hasLayer: &hasLayer, matched: &matched, added: &added)
        }
        used = max(s.counts.count, s.oldHashes.count, s.newHashes.count)
        s.each.removeAll(keepingCapacity: true)

        // A balanced record keeps its pixels only if its relative order
        // and the layers enclosing it are unchanged on both sides.
        var j = 0
        var oldGap = 0, newGap = 0
        var layersSafe: Bool?
        func matchGap(_ i: Int, _ j: Int) {
            guard oldGap < i, newGap < j, s.symPairs.count < maxRects else { return }
            if layersSafe == nil {
                func unchanged(_ records: [RenderInstance], _ hashes: [UInt64]) -> Bool {
                    for (k, h) in hashes.enumerated() {
                        let kind = records[start + k].params.y
                        if (kind == KIND_LAYER || kind == KIND_LAYER_END) && s.counts[h]?.0 != 0 { return false }
                    }
                    return true
                }
                let balanced = !hasLayer || (unchanged(old, s.oldHashes) && unchanged(new, s.newHashes))
                layersSafe = balanced && middleLayersSafe(prefix: old[..<start],
                                                           old: old[start..<(start + oldCount)],
                                                           new: new[start..<(start + newCount)])
            }
            guard layersSafe == true else { return }
            collectGapPairs(old, new, start: start, size: size, oldHashes: s.oldHashes,
                            newHashes: s.newHashes, counts: s.counts,
                            oldGap: oldGap..<i, newGap: newGap..<j, pairs: &s.symPairs)
        }
        var oldBase: Int32 = 0, newBase: Int32 = 0
        if hasLayer {
            s.oldLayers.removeAll(keepingCapacity: true)
            s.newLayers.removeAll(keepingCapacity: true)
        }
        for (i, h) in s.oldHashes.enumerated() {
            if s.counts[h]?.0 != 0 {
                if hasLayer { stepLayerStack(old[start + i], hash: h, baseDepth: &oldBase, stack: &s.oldLayers) }
                continue
            }
            while j < newCount, s.counts[s.newHashes[j]]?.0 != 0 {
                if hasLayer {
                    stepLayerStack(new[start + j], hash: s.newHashes[j], baseDepth: &newBase, stack: &s.newLayers)
                }
                j += 1
            }
            guard j < newCount && s.newHashes[j] == h else {
                used = max(used, s.each.count)
                return union(.all)
            }
            matchGap(i, j)
            oldGap = i+1
            newGap = j+1
            if hasLayer {
                if oldBase != newBase || s.oldLayers != s.newLayers,
                   let r = instanceBounds(old[start + i], size: size) { s.each.append(r) }
                stepLayerStack(old[start + i], hash: h, baseDepth: &oldBase, stack: &s.oldLayers)
                stepLayerStack(new[start + j], hash: h, baseDepth: &newBase, stack: &s.newLayers)
            }
            j += 1
        }
        for k in j..<newCount {
            let h = s.newHashes[k]
            if s.counts[h]?.0 == 0 {
                used = max(used, s.each.count)
                return union(.all)
            }
            if hasLayer { stepLayerStack(new[start + k], hash: h, baseDepth: &newBase, stack: &s.newLayers) }
        }
        if hasLayer && (oldBase != newBase ||
            (s.oldLayers != s.newLayers && s.oldLayers.allSatisfy { s.counts[$0]?.0 == 0 }
                && s.newLayers.allSatisfy { s.counts[$0]?.0 == 0 })) {
            used = max(used, s.each.count)
            return (.all, false)
        }
        matchGap(oldCount, newCount)
        if s.symPairs.isEmpty {
            for entry in s.counts.values where entry.0 != 0 {
                let at = entry.1
                let instance = at < oldCount ? old[start + at] : new[start + at - oldCount]
                if instance.params.y != KIND_LAYER, let r = instanceBounds(instance, size: size) { s.each.append(r) }
            }
        } else {
            emitSymmetricEdges(old, new, size: size, scratch: &s, sparse: false)
            // A resized occurrence and an identical sibling can cross another
            // painter-order anchor independently. Only spare the paired slot.
            for (i,h) in s.oldHashes.enumerated() where (s.counts[h]?.0 ?? 0) > 0 {
                let index = start + i
                guard !s.symPairs.contains(where: { $0.oldIndex == index }) else { continue }
                if let r = instanceBounds(old[index], size: size) { s.each.append(r) }
            }
            for (j,h) in s.newHashes.enumerated() where (s.counts[h]?.0 ?? 0) < 0 {
                let index = start + j
                guard !s.symPairs.contains(where: { $0.newIndex == index }) else { continue }
                if let r = instanceBounds(new[index], size: size) { s.each.append(r) }
            }
        }
        if hasLayer && (!expandChangedLayers(full: old, start: start, hashes: s.oldHashes, counts: s.counts,
                                             size: size, clipStack: &s.clipStack, each: &s.each)
            || !expandChangedLayers(full: new, start: start, hashes: s.newHashes, counts: s.counts,
                                    size: size, clipStack: &s.clipStack, each: &s.each)) {
            used = max(used, s.each.count)
            return (.all, false)
        }
        return finish()
    }
}
