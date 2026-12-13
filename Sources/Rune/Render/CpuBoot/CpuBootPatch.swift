/// A bounded edit of stable instance slots. No retained bin, hash, target or
/// atlas sample changes until the full plan has passed admission.
struct CpuBootPatch {
    private struct TileRange: Equatable {
        let x: Range<UInt32>
        let y: Range<UInt32>

        init(_ b: SIMD4<Int32>, bins: CpuBootBin.Bins) {
            if b.z <= b.x || b.w <= b.y {
                x = 0..<0
                y = 0..<0
            } else {
                let tw = CpuBootBin.tileW, th = CpuBootBin.tileH
                let x0 = min(bins.cols, UInt32(max(0, b.x)) / tw)
                let y0 = min(bins.rows, UInt32(max(0, b.y)) / th)
                x = x0..<min(bins.cols, (UInt32(max(0, b.z)) + tw - 1) / tw)
                y = y0..<min(bins.rows, (UInt32(max(0, b.w)) + th - 1) / th)
            }
        }

        func contains(_ tx: UInt32, _ ty: UInt32) -> Bool {
            x.contains(tx) && y.contains(ty)
        }
    }

    private struct ShiftVote {
        var delta = SIMD2<Int32>.zero
        var count = 0
    }

    private var bounds: [SIMD4<Int32>] = []
    private var edits: [UInt64] = []
    private var shiftVotes = Array(repeating: ShiftVote(), count: 4)
    private var decrements = 0
    private var scanned = 0
    private var culledDelta = 0
    private var geometry = false
    static let limit = 1024

    static func safeKind(_ kind: Float) -> Bool {
        switch kind {
        case KIND_RECT, KIND_SHADOW, KIND_GLYPH, KIND_INSET, KIND_GRADIENT,
             KIND_SEGMENT, KIND_TRIANGLE, KIND_IMAGE, KIND_DASHED, KIND_RADIAL:
            return true
        default:
            return false
        }
    }

    mutating func reset() {
        geometry = false
        decrements = 0
        culledDelta = 0
        scanned = 0
        bounds.removeAll(keepingCapacity: true)
        edits.removeAll(keepingCapacity: true)
        for n in shiftVotes.indices { shiftVotes[n].count = 0 }
    }

    mutating func trim() {
        if bounds.capacity > 256 { bounds = [] }
        if edits.capacity > 512 { edits = [] }
    }

    mutating func appendRecolor(_ b: SIMD4<Int32>) {
        bounds.append(b)
    }

    mutating func appendMovement(_ instance: RenderInstance, old: RenderInstance,
                                 oldBounds: SIMD4<Int32>, size: (Int, Int), bins: CpuBootBin.Bins) -> Bool {
        guard Self.safeKind(instance.params.y), Self.safeKind(old.params.y) else { return false }
        let b = CpuBootBin.pixelBounds(instance, width: Int32(size.0), height: Int32(size.1))
        guard !bins.mayOcclude(instance, bounds: b, size: size),
              !bins.mayOcclude(old, bounds: oldBounds, size: size) else { return false }
        bounds.append(b)
        geometry = true
        // Leave large integral translations to the two-axis scroll planner.
        if (instance.params.y == KIND_RECT || instance.params.y == KIND_GLYPH)
            && instance.params.y == old.params.y && instance.rect.z == old.rect.z && instance.rect.w == old.rect.w {
            let dx = instance.rect.x - old.rect.x, dy = instance.rect.y - old.rect.y
            if (dx != 0 || dy != 0) && dx.rounded() == dx && dy.rounded() == dy
                && abs(dx) < Float(size.0) && abs(dy) < Float(size.1) {
                vote(SIMD2(Int32(dx), Int32(dy)))
            }
        }
        return true
    }

    private mutating func vote(_ delta: SIMD2<Int32>) {
        for slot in shiftVotes.indices where shiftVotes[slot].count > 0 && shiftVotes[slot].delta == delta {
            shiftVotes[slot].count += 1
            return
        }
        for slot in shiftVotes.indices where shiftVotes[slot].count == 0 {
            shiftVotes[slot] = ShiftVote(delta: delta, count: 1)
            return
        }
        for slot in shiftVotes.indices { shiftVotes[slot].count -= 1 }
        decrements += 1
    }

    private mutating func visit(_ tile: Int, _ instance: UInt32, add: Bool?, bins: CpuBootBin.Bins,
                                cap: Int, dirty: inout [UInt32], marked: inout [Bool]) -> Bool {
        if bins.covered[tile], let first = bins.tile(tile).first, instance < first {
            scanned += 1
            if let add { culledDelta += add ? 1 : -1 }
            return scanned <= 8192
        }
        if let add {
            guard edits.count < 4096 else { return false }
            edits.append(UInt64(tile) << 33 | UInt64(instance) << 1 | (add ? 1 : 0))
        }
        if !marked[tile] {
            guard dirty.count < cap else { return false }
            marked[tile] = true
            dirty.append(UInt32(tile))
        }
        return true
    }

    mutating func plan(_ bins: CpuBootBin.Bins, changes: [UInt32],
                       dirty: inout [UInt32], marked: inout [Bool]) -> Bool {
        let count = bins.tileCount
        guard count <= Int(Int32.max) else { return false }
        let cap = geometry || changes.count > 256 ? 128 : Int.max
        marked.removeAll(keepingCapacity: true)
        marked.append(contentsOf: repeatElement(false, count: count))
        dirty.removeAll(keepingCapacity: true)
        for (n, id) in changes.enumerated() {
            let old = TileRange(bins.bounds[Int(id)], bins: bins)
            let new = TileRange(bounds[n], bins: bins)
            for y in old.y {
                for x in old.x {
                    let removal: Bool? = new.contains(x, y) ? nil : false
                    guard visit(Int(y * bins.cols + x), id, add: removal, bins: bins,
                                cap: cap, dirty: &dirty, marked: &marked) else { return false }
                }
            }
            if old != new {
                for y in new.y {
                    for x in new.x where !old.contains(x, y) {
                        guard visit(Int(y * bins.cols + x), id, add: true, bins: bins,
                                    cap: cap, dirty: &dirty, marked: &marked) else { return false }
                    }
                }
            }
        }
        if !bins.blurs.isEmpty && !dirty.isEmpty {
            CpuPainter.propagateBlurDamage(bins, dirty: &marked)
            dirty.removeAll(keepingCapacity: true)
            for t in marked.indices where marked[t] { dirty.append(UInt32(t)) }
            guard dirty.count <= cap else { return false }
        } else if dirty.count > 1 {
            dirty.sort()
        }
        if geometry && dirty.count >= 16 && shiftVotes.contains(where: { $0.count + decrements >= 8 }) {
            return false
        }
        edits.sort()
        return true
    }

    mutating func apply(_ changes: [UInt32], to bins: inout CpuBootBin.Bins, spare: inout CpuBootBin.Bins) {
        if geometry {
            for (n, id) in changes.enumerated() { bins.bounds[Int(id)] = bounds[n] }
            bins.culled += culledDelta
            if !edits.isEmpty { bins.applyEdits(edits, spare: &spare) }
        }
    }
}

extension CpuBootBin.Bins {
    func coveredRange(_ b: SIMD4<Int32>, size: (Int, Int)) -> (UInt32, UInt32, UInt32, UInt32) {
        guard b.z > b.x, b.w > b.y else { return (0, 0, 0, 0) }
        let tw = CpuBootBin.tileW, th = CpuBootBin.tileH
        let x0 = (UInt32(max(0, b.x)) + tw - 1) / tw
        let y0 = (UInt32(max(0, b.y)) + th - 1) / th
        let x1 = b.z >= size.0 ? cols : min(cols, UInt32(max(0, b.z)) / tw)
        let y1 = b.w >= size.1 ? rows : min(rows, UInt32(max(0, b.w)) / th)
        return (x0, x1, y0, y1)
    }

    func mayOcclude(_ instance: RenderInstance, bounds: SIMD4<Int32>, size: (Int, Int)) -> Bool {
        guard instance.params.y == KIND_RECT else { return false }
        let (x0, x1, y0, y1) = coveredRange(bounds, size: size)
        return x0 < x1 && y0 < y1 && CpuBootBin.opaqueBox(instance) != nil
    }

    /// The high 31 bits of each sorted edit select a tile. Copy untouched
    /// ranges in bulk and merge changes into the existing painter order.
    fileprivate mutating func applyEdits(_ edits: [UInt64], spare: inout CpuBootBin.Bins) {
        spare.index.removeAll(keepingCapacity: true)
        spare.index.reserveCapacity(index.count + edits.count)
        spare.start.removeAll(keepingCapacity: true)
        spare.start.reserveCapacity(start.count)
        var cursor = 0
        var previous = 0
        for tile in 0..<tileCount {
            spare.start.append(UInt32(spare.index.count + Int(start[tile]) - previous))
            guard cursor < edits.count, edits[cursor] >> 33 == tile else { continue }
            let end = Int(start[tile + 1])
            while cursor < edits.count && edits[cursor] >> 33 == tile {
                let edit = edits[cursor]
                let id = UInt32(truncatingIfNeeded: edit >> 1)
                let first = previous
                previous = max(previous, Int(start[tile]))
                while previous < end && index[previous] < id { previous += 1 }
                spare.index.append(contentsOf: index[first..<previous])
                if edit & 1 != 0 {
                    spare.index.append(id)
                } else {
                    precondition(previous < end && index[previous] == id)
                    previous += 1
                }
                cursor += 1
            }
            spare.index.append(contentsOf: index[previous..<end])
            previous = end
        }
        spare.index.append(contentsOf: index[previous...])
        spare.start.append(UInt32(spare.index.count))
        swap(&index, &spare.index)
        swap(&start, &spare.start)
    }
}
