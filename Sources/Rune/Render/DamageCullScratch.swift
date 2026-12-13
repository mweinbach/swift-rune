/// Geometry cache shared between ordinary retained frames and loop updates.
/// Each block spans 64 128-byte instances. Color changes can reuse the bounds.
struct DamageCullScratch: Sendable {
    private struct Block: Sendable {
        var digest: SIMD2<UInt64>
        let containsLayer: Bool
    }

    private static let blockSize = 64
    private static let trimCap = 16_384
    private(set) var units: [DamageCull.Unit] = []
    private(set) var fullRebuilds: UInt64 = 0
    private(set) var patchedBlocks: UInt64 = 0
    private var blocks: [Block] = []
    private var key: (size: DamageCull.Size, count: Int, hasLayers: Bool)?
    private var runs: [[Range<Int>]] = []
    private var spare: [[Range<Int>]] = []

    var storageBytes: Int {
        var total = units.capacity * MemoryLayout<DamageCull.Unit>.stride
        total += blocks.capacity * MemoryLayout<Block>.stride
        total += DamageMemory.runsBytes(runs) + DamageMemory.runsBytes(spare)
        return total
    }

    /// A submitted or cycle-cached run table can share storage with scratch.
    /// Read its buffer identity without triggering a copy of either table.
    func shares(_ table: SharedDamageRuns) -> Bool {
        runs.withUnsafeBufferPointer { lhs in
            table.runs.withUnsafeBufferPointer { rhs in
                lhs.baseAddress == rhs.baseAddress && lhs.count == rhs.count
            }
        }
    }

    mutating func trimUnused() {
        DamageMemory.trim(&units, floor: 1024)
        DamageMemory.trim(&blocks, floor: 16)
        DamageMemory.trim(&runs, floor: FrameDamage.maxRects)
        for i in runs.indices where DamageMemory.needsTrim(runs[i], floor: 32) {
            DamageMemory.trim(&runs[i], floor: 32)
        }
        spare = []
    }

    mutating func clear() {
        units = []
        blocks = []
        key = nil
        runs = []
        spare = []
    }

    private static func digest(_ block: ArraySlice<RenderInstance>, containsLayer: Bool) -> SIMD2<UInt64> {
        let k0: UInt64 = 0x9E37_79B9_7F4A_7C15, k1: UInt64 = 0xBF58_476D_1CE4_E5B9
        let k2: UInt64 = 0x94D0_49BB_1331_11EB, k3: UInt64 = 0xA076_1D64_78BD_642F
        @inline(__always) func rotate(_ x: UInt64, _ n: Int) -> UInt64 { x << n | x >> (64 - n) }
        @inline(__always) func mix(_ x: UInt64, _ k: UInt64) -> UInt64 {
            let y = x &* k
            return y ^ (y >> 31)
        }
        @inline(__always) func lane(_ h: UInt64, _ q: SIMD4<Float>, _ k: UInt64) -> UInt64 {
            let a = UInt64(q.x.bitPattern) | UInt64(q.y.bitPattern) << 32
            let b = UInt64(q.z.bitPattern) | UInt64(q.w.bitPattern) << 32
            return rotate((h ^ a) &* k, 27) &+ b
        }
        let n = UInt64(block.count)
        var h0 = n &* k0 ^ 0x243F_6A88_85A3_08D3, h1 = n &* k1 ^ 0x1319_8A2E_0370_7344
        var h2 = n &* k2 ^ 0xA409_3822_299F_31D0, h3 = n &* k3 ^ 0x082E_FA98_EC4E_6C89
        for item in block {
            h0 = lane(h0, item.rect, k0)
            h1 = lane(h1, item.params, k1)
            h2 = lane(h2, item.uv, k2)
            h3 = lane(h3, item.clip, k3)
            if containsLayer && item.primitiveKind == .layer {
                h0 = lane(h0, item.fill, k2)
                h1 = lane(h1, item.border, k3)
                if DamageCull.plainInline(item) { h2 ^= k2 }
            }
        }
        let a = mix(h0 ^ rotate(h2, 17), k0) ^ mix(rotate(h1, 29) ^ h3, k1)
        let b = mix(h1 ^ rotate(h3, 23), k2) ^ mix(rotate(h2, 31) ^ h0, k3)
        return SIMD2(mix(a ^ rotate(b, 29), k2), mix(b ^ rotate(a, 33), k3))
    }

    private static func hasLayer(_ block: ArraySlice<RenderInstance>) -> Bool {
        block.contains { $0.primitiveKind == .layer || $0.primitiveKind == .layerEnd }
    }

    private func unitIndex(for start: Int) -> Int {
        var lo = 0, hi = units.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if units[mid].range.upperBound <= start { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    private mutating func patch(_ items: [RenderInstance], size: DamageCull.Size, hasLayers: Bool) -> Bool {
        let maximum = max(blocks.count, 4) / 4
        var dirty = 0, lastLayer = -1
        for i in blocks.indices {
            let start = i * Self.blockSize
            let block = items[start..<min(start + Self.blockSize, items.count)]
            let prior = blocks[i]
            let hash = Self.digest(block, containsLayer: prior.containsLayer)
            if prior.digest == hash { continue }
            dirty += 1
            guard !prior.containsLayer, dirty <= maximum, !Self.hasLayer(block) else { return false }
            let unit = hasLayers ? unitIndex(for: start) : start
            guard units.indices.contains(unit) else { return false }
            if units[unit].range.count > 1 {
                // An isolated layer can cover several complete middle blocks.
                if lastLayer != unit {
                    var rect = DamageCull.Edges.zero
                    for index in units[unit].range {
                        rect = DamageCull.union(rect, DamageCull.bounds(items[index], size: size))
                    }
                    units[unit].bounds = rect
                    lastLayer = unit
                }
            } else {
                for index in block.indices {
                    units[unit + (index - start)].bounds = DamageCull.bounds(items[index], size: size)
                }
            }
            blocks[i].digest = hash
            patchedBlocks &+= 1
        }
        return true
    }

    mutating func sync(_ items: [RenderInstance], size: DamageCull.Size) throws(LoopDamageDecline) {
        if let key, key.size == size && key.count == items.count,
           patch(items, size: size, hasLayers: key.hasLayers) { return }
        key = nil
        blocks.removeAll(keepingCapacity: true)
        try DamageCull.buildUnits(items, size: size, into: &units)
        var anyLayers = false
        for start in stride(from: 0, to: items.count, by: Self.blockSize) {
            let block = items[start..<min(start + Self.blockSize, items.count)]
            let contains = Self.hasLayer(block)
            anyLayers = anyLayers || contains
            blocks.append(Block(digest: Self.digest(block, containsLayer: contains), containsLayer: contains))
        }
        key = (size, items.count, anyLayers)
        fullRebuilds &+= 1
        if units.capacity > Self.trimCap && units.capacity / 4 > items.count {
            units = Array(units[...].map { $0 })
            blocks = Array(blocks[...].map { $0 })
            units.reserveCapacity(max(items.count * 2, 1024))
            blocks.reserveCapacity(max(blocks.count * 2, 16))
        }
    }

    /// A gap of up to 16 instances may be cheaper than a new draw call.
    /// Never bridge an isolated scope, backdrop blur or custom effect.
    mutating func cull(_ items: [RenderInstance], size: DamageCull.Size, rects: [DamageCull.Edges],
                       always: [UInt32] = []) throws(LoopDamageDecline) -> SharedDamageRuns {
        try sync(items, size: size)
        while runs.count > rects.count { spare.append(runs.removeLast()) }
        while runs.count < rects.count { runs.append(spare.popLast() ?? []) }
        for i in runs.indices { runs[i].removeAll(keepingCapacity: true) }
        var foundLayer = false
        var clips: [DamageCull.Edges] = []
        var inlineClips: [Int: DamageCull.Edges] = [:]
        let full = DamageCull.Edges(0, 0, Int32(clamping: size.0), Int32(clamping: size.1))
        for base in stride(from: 0, to: rects.count, by: 64) {
            let end = min(base + 64, rects.count)
            var cursor = 0
            var canBridge: UInt64 = 0
            for unit in units {
                let at = unit.range.lowerBound
                let kind = items[at].primitiveKind
                if unit.range.count == 1 && (kind == .layer || kind == .layerEnd) {
                    if kind == .layer {
                        let c = items[at].clip
                        let rounded = SIMD4(c.x.rounded(), c.y.rounded(), c.z.rounded(), c.w.rounded())
                        let rect = c == NO_CLIP ? full : DamageCull.paddedEdges(rounded, pad: 0, size: size) ?? .zero
                        clips.append(DamageCull.intersection(clips.last ?? full, rect))
                    } else {
                        _ = clips.popLast()
                    }
                    canBridge = 0
                    continue
                }
                while cursor < always.count, UInt64(always[cursor]) < UInt64(at) { cursor += 1 }
                let required = cursor < always.count && UInt64(always[cursor]) < UInt64(unit.range.upperBound)
                let barrier = kind == .layer || kind == .effect || kind == .backdropBlur
                let bounds = clips.last.map { DamageCull.intersection($0, unit.bounds) } ?? unit.bounds
                let visible = !DamageCull.empty(bounds)
                for i in base..<end {
                    let bit = UInt64(1) << (i - base)
                    if !required && (!visible || !DamageCull.reaches(bounds, rects[i])) {
                        if barrier { canBridge &= ~bit }
                        continue
                    }
                    if kind == .layer { foundLayer = true }
                    if canBridge & bit != 0, let last = runs[i].last, at - last.upperBound <= 16 {
                        let index = runs[i].count - 1
                        runs[i][index] = last.lowerBound..<unit.range.upperBound
                    } else {
                        runs[i].append(unit.range)
                        if let clip = clips.last, clip != full { inlineClips[at] = clip }
                    }
                    canBridge |= bit
                }
            }
        }
        return SharedDamageRuns(runs: runs, layersReached: foundLayer, inlineClips: inlineClips)
    }
}
