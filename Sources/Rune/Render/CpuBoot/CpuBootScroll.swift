import Foundation

/// Reuse a translated CPU frame only after the new tile's ordered draw list
/// matches the old pixels that will move underneath it.
public enum CpuBootScroll {
    public struct Prev: Sendable {
        public var instances: [RenderInstance]
        public var bins: CpuBootBin.Bins
        var atlasResets: Int = 0
        var samples: [UInt32: UInt64] = [:]

        static func collectSamples(_ instances: [RenderInstance], atlas: inout CpuBootAtlasDamage) -> [UInt32: UInt64] {
            var result: [UInt32: UInt64] = [:]
            for (n, instance) in instances.enumerated() where instance.params.y == KIND_IMAGE || instance.params.y == KIND_GLYPH {
                result[UInt32(n)] = atlas.sample(instance)
            }
            return result
        }
    }

    public struct Shift: Sendable {
        public let rect: [UInt32]
        public let dx: Int32
        public let dy: Int32
        public let clean: [Bool]
    }

    enum Axis { case vertical, horizontal, both }

    static func key(of inst: RenderInstance, axis: Axis = .vertical) -> UInt64 {
        let points = inst.points()
        let y: UInt32 = points.yWordsMask() | (1 << InstanceWord.rectY)
            | (1 << InstanceWord.clipY0) | (1 << InstanceWord.clipY1)
        let x: UInt32 = points.xWordsMask() | (1 << InstanceWord.rectX)
            | (1 << InstanceWord.clipX0) | (1 << InstanceWord.clipX1)
        let skip = axis == .vertical ? y : axis == .horizontal ? x : x | y
        return withUnsafeBytes(of: inst) { raw in
            var h: UInt64 = 0
            for (k, w) in raw.bindMemory(to: UInt32.self).enumerated() where skip & (1 << k) == 0 {
                h = ((h << 5 | h >> 59) ^ UInt64(w)) &* 0x517c_c1b7_2722_0a95
            }
            return h
        }
    }

    private static func identical(_ a: RenderInstance, _ b: RenderInstance) -> Bool {
        withUnsafeBytes(of: a) { left in
            withUnsafeBytes(of: b) { left.elementsEqual($0) }
        }
    }

    static func movedBy(_ a: RenderInstance, _ b: RenderInstance, dx: Int32, dy: Int32) -> Bool {
        guard a.rect.x == b.rect.x + Float(dx), a.rect.y == b.rect.y + Float(dy) else { return false }
        var shifted = b
        shifted.translateGeometry(dx: Float(dx), dy: Float(dy))
        shifted.clip = a.clip
        return identical(a, shifted)
    }

    private static func compatible(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ dx: Int32, _ dy: Int32) -> Bool {
        (a.x == b.x || a.x == b.x + Float(dx)) && (a.y == b.y || a.y == b.y + Float(dy)) &&
        (a.z == b.z || a.z == b.z + Float(dx)) && (a.w == b.w || a.w == b.w + Float(dy))
    }

    private static func overlap(_ a: RenderInstance, _ b: RenderInstance,
                                dx: Int32, dy: Int32, size: (Int, Int)) -> SIMD4<UInt32>? {
        let inset = CpuBootShade.Clip.of(a).inset()
        func whole(_ c: SIMD4<Float>) -> SIMD4<Float> {
            SIMD4(max(c.x + inset.x, 0), max(c.y + inset.y, 0),
                  min(c.z - inset.z, Float(size.0)), min(c.w - inset.w, Float(size.1)))
        }
        let next = whole(a.clip), old = whole(b.clip)
        let x0 = ceilf(max(next.x, old.x + Float(dx)) - 0.5)
        let y0 = ceilf(max(next.y, old.y + Float(dy)) - 0.5)
        let x1 = floorf(min(next.z, old.z + Float(dx)) - 0.5) + 1
        let y1 = floorf(min(next.w, old.w + Float(dy)) - 0.5) + 1
        guard x1 > x0, y1 > y0, let left = UInt32(exactly: x0), let top = UInt32(exactly: y0),
              let right = UInt32(exactly: x1), let bottom = UInt32(exactly: y1) else { return nil }
        return SIMD4(left, top, right, bottom)
    }

    private struct Vote {
        let delta: SIMD2<Int32>
        var rect: SIMD4<UInt32>
        var count = 1
    }

    /// Prefer a single-axis scroll. Two-axis searches omit ambiguous runs of
    /// more than 32 identical glyphs, which would otherwise be quadratic.
    private static func vote(_ old: [RenderInstance], _ scene: CpuBootScene, axis: Axis) -> Vote? {
        @inline(__always)
        func isVoter(_ i: RenderInstance) -> Bool { i.params.y == KIND_GLYPH || i.params.y == KIND_RECT }
        var index: [(UInt64, Int)] = []
        index.reserveCapacity(old.count)
        for (n, inst) in old.enumerated() where isVoter(inst) {
            index.append((key(of: inst, axis: axis), n))
        }
        index.sort { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }
        var votes: [Vote] = []
        for inst in scene.instances where isVoter(inst) {
            let stamp = key(of: inst, axis: axis)
            var lo = 0, hi = index.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if index[mid].0 < stamp { lo = mid + 1 } else { hi = mid }
            }
            if axis == .both, lo + 32 < index.count, index[lo + 32].0 == stamp { continue }
            var best: (delta: SIMD2<Int32>, index: Int)?
            var distance = UInt64.max
            for at in lo..<index.count {
                let entry = index[at]
                if entry.0 != stamp { break }
                let candidate = old[entry.1]
                let x = axis == .vertical ? Float(0) : inst.rect.x - candidate.rect.x
                let y = axis == .horizontal ? Float(0) : inst.rect.y - candidate.rect.y
                guard abs(x) < Float(scene.size.0), abs(y) < Float(scene.size.1),
                      let dx = Int32(exactly: x), let dy = Int32(exactly: y) else { continue }
                let d = UInt64(dx.magnitude) + UInt64(dy.magnitude)
                guard d < distance, compatible(inst.clip, candidate.clip, dx, dy),
                      movedBy(inst, candidate, dx: dx, dy: dy) else { continue }
                best = (SIMD2(dx, dy), entry.1)
                distance = d
                if d == 0 { break }
            }
            guard let best, distance != 0,
                  let clip = overlap(inst, old[best.index], dx: best.delta.x, dy: best.delta.y,
                                     size: scene.size) else { continue }
            if let k = votes.firstIndex(where: { $0.delta == best.delta }) {
                let prev = votes[k].rect
                votes[k].rect = SIMD4(min(prev.x, clip.x), min(prev.y, clip.y), max(prev.z, clip.z), max(prev.w, clip.w))
                votes[k].count += 1
            } else {
                votes.append(Vote(delta: best.delta, rect: clip))
            }
        }
        var winner: Vote?
        for v in votes where v.count >= 8 && v.count >= (winner?.count ?? 0) { winner = v }
        return winner
    }

    public static func plan(prev: Prev, scene: CpuBootScene, bins: CpuBootBin.Bins,
                            exec: any CpuBootExec) -> Shift? {
        var atlas = CpuBootAtlasDamage()
        _ = atlas.update(scene)
        return plan(prev: prev, scene: scene, bins: bins, exec: exec, samples: Prev.collectSamples(scene.instances, atlas: &atlas))
    }

    static func plan(prev: Prev, scene: CpuBootScene, bins: CpuBootBin.Bins,
                     exec: any CpuBootExec, samples: [UInt32: UInt64]?) -> Shift? {
        guard prev.bins.cols == bins.cols, prev.bins.rows == bins.rows,
              let motion = vote(prev.instances, scene, axis: .vertical)
                ?? vote(prev.instances, scene, axis: .horizontal)
                ?? vote(prev.instances, scene, axis: .both) else { return nil }
        let dx = motion.delta.x, dy = motion.delta.y
        let rect = motion.rect
        let width = UInt32(scene.size.0), height = UInt32(scene.size.1)
        var clean = [Bool](repeating: false, count: bins.tileCount)
        CpuBootParallel.fill(&clean, range: 0..<bins.tileCount, chunk: Int(bins.cols), exec: exec) { t in
            if bins.quiet[t] { return false }
            let x = UInt32(t) % bins.cols * CpuBootBin.tileW, y = UInt32(t) / bins.cols * CpuBootBin.tileH
            let x1 = min(width, x + CpuBootBin.tileW), y1 = min(height, y + CpuBootBin.tileH)
            guard x < rect.z && y < rect.w && x1 > rect.x && y1 > rect.y else { return false }
            let tile = SIMD4(Int32(x), Int32(y), Int32(x1), Int32(y1))
            return tileMoved(prev: prev, scene: scene, bins: bins, samples: samples, tile: t, r: tile, dx: dx, dy: dy)
        }
        return Shift(rect: [rect.x, rect.y, rect.z, rect.w], dx: dx, dy: dy, clean: clean)
    }

    /// An unaligned diagonal move intersects at most four old tiles.
    /// Merge their sorted instance indices, removing duplicates in painter order.
    private static func tileMoved(
        prev: Prev, scene: CpuBootScene, bins: CpuBootBin.Bins, samples: [UInt32: UInt64]?,
        tile: Int, r: SIMD4<Int32>, dx: Int32, dy: Int32
    ) -> Bool {
        let delta = SIMD4(dx, dy, dx, dy)
        let back = r &- delta
        guard back.x >= 0, back.y >= 0, back.z > back.x, back.w > back.y,
              back.z <= scene.size.0, back.w <= scene.size.1 else { return false }
        let ob = prev.bins
        var pos = SIMD4<UInt32>.zero, ends = pos
        var count = 0
        for row in UInt32(back.y) / CpuBootBin.tileH...UInt32(back.w - 1) / CpuBootBin.tileH {
            for col in UInt32(back.x) / CpuBootBin.tileW...UInt32(back.z - 1) / CpuBootBin.tileW {
                let t = Int(row * ob.cols + col)
                pos[count] = ob.start[t]
                ends[count] = ob.start[t + 1]
                count += 1
            }
        }
        func nextOld() -> UInt32? {
            while true {
                var first: UInt32 = .max
                for k in 0..<count where pos[k] < ends[k] { first = min(first, ob.index[Int(pos[k])]) }
                guard first != .max else { return nil }
                for k in 0..<count where pos[k] < ends[k] && ob.index[Int(pos[k])] == first { pos[k] += 1 }
                let b = ob.bounds[Int(first)]
                if b.x < back.z && b.z > back.x && b.y < back.w && b.w > back.y { return first }
            }
        }
        func cut(_ a: SIMD4<Int32>, _ b: SIMD4<Int32>) -> SIMD4<Int32> {
            SIMD4(max(a.x, b.x), max(a.y, b.y), min(a.z, b.z), min(a.w, b.w))
        }
        let both = SIMD4<Float>(Float(min(r.x, back.x)), Float(min(r.y, back.y)),
                                Float(max(r.z, back.z)), Float(max(r.w, back.w)))
        func matches(_ n: UInt32, _ m: UInt32) -> Bool {
            guard cut(bins.bounds[Int(n)], r) == cut(ob.bounds[Int(m)], back) &+ delta else { return false }
            return sameInstance(scene: scene, bins: bins, prev: prev, samples: samples, n: n, m: m,
                                dx: dx, dy: dy, r: SIMD4<Float>(r), back: SIMD4<Float>(back), both: both)
        }
        var current = bins.tile(tile).makeIterator()
        if bins.covered[tile] {
            guard let first = current.next() else { return false }
            while true {
                guard let m = nextOld() else { return false }
                if ob.within[Int(m)] == CpuBootBin.topLayer && matches(first, m) { break }
            }
        }
        while let n = current.next() {
            guard let m = nextOld(), matches(n, m) else { return false }
        }
        return nextOld() == nil
    }

    private static func sameInstance(
        scene: CpuBootScene, bins: CpuBootBin.Bins, prev: Prev, samples: [UInt32: UInt64]?,
        n: UInt32, m: UInt32, dx: Int32, dy: Int32, r: SIMD4<Float>, back: SIMD4<Float>, both: SIMD4<Float>
    ) -> Bool {
        let a = scene.instances[Int(n)], b = prev.instances[Int(m)]
        guard let kind = a.primitiveKind, kind != .effect, kind != .backdropBlur else { return false }
        let marker = kind == .layer || kind == .layerEnd
        if marker {
            guard let p = bins.scope[n], let q = prev.bins.scope[m] else { return false }
            let layer = bins.layers[Int(p)], old = prev.bins.layers[Int(q)]
            guard layer.turn == nil, old.turn == nil, layer.cacheRef == nil, old.cacheRef == nil else { return false }
            if layer.show.isInlineCutout || old.show.isInlineCutout {
                guard case let .inlineCutout(current) = layer.show, case let .inlineCutout(last) = old.show,
                      layer.bounds == old.bounds &+ SIMD4(dx, dy, dx, dy) else { return false }
                let next = bins.inlineCutouts[current], before = prev.bins.inlineCutouts[last]
                guard next.holeCount == before.holeCount else { return false }
                for k in 0..<Int(next.holeCount) {
                    guard next.holes[k] == before.holes[k] + SIMD4(Float(dx), Float(dy), 0, 0) else { return false }
                }
                let left = scene.instances[Int(layer.begin)], right = prev.instances[Int(old.begin)]
                let leaf = scene.instances[Int(next.leafInstance)], source = prev.instances[Int(before.leafInstance)]
                if leaf.params.y == KIND_IMAGE && !sameSample(prev, samples, next.leafInstance, before.leafInstance) {
                    return false
                }
                return movedBy(left, right, dx: dx, dy: dy) && clipSame(left, right, dx, dy, r, back, both)
                    && movedBy(leaf, source, dx: dx, dy: dy) && clipSame(leaf, source, dx, dy, r, back, both)
            }
        }
        if identical(a, b) {
            if marker {
                return layerSame(bins: bins, prev: prev, n: n, m: m, dx: 0, dy: 0)
                    && layerCovers(scene: scene, bins: bins, n: n, both: both, dx: dx, dy: dy)
            }
            return flatOver(a, both) || (dx == 0 && axisAlike(a, both, horizontal: false))
                || (dy == 0 && axisAlike(a, both, horizontal: true))
        }
        guard movedBy(a, b, dx: dx, dy: dy) else { return false }
        if kind == .glyph && prev.atlasResets != scene.atlasResets { return false }
        if (kind == .image || kind == .glyph) && !sameSample(prev, samples, n, m) { return false }
        guard clipSame(a, b, dx, dy, r, back, both) else { return false }
        return !marker || layerSame(bins: bins, prev: prev, n: n, m: m, dx: dx, dy: dy)
    }

    private static func sameSample(_ prev: Prev, _ samples: [UInt32: UInt64]?, _ n: UInt32, _ m: UInt32) -> Bool {
        guard let samples else { return true }
        guard let hash = samples[n] else { return false }
        return hash == prev.samples[m]
    }

    private static func clipSame(_ a: RenderInstance, _ b: RenderInstance, _ dx: Int32, _ dy: Int32,
                                 _ r: SIMD4<Float>, _ back: SIMD4<Float>, _ both: SIMD4<Float>) -> Bool {
        let next = a.clip, old = b.clip
        guard next.z > next.x, next.w > next.y, old.z > old.x, old.w > old.y else { return false }
        let delta = SIMD4(Float(dx), Float(dy), Float(dx), Float(dy))
        let translated = old + delta
        if next == translated { return true }
        let clip = CpuBootShade.Clip.of(a)
        let inset = clip.inset()
        for k in 0..<4 where next[k] != translated[k] {
            if k < 2 {
                guard r[k] + 0.5 >= next[k] + inset[k], back[k] + 0.5 >= old[k] + inset[k] else { return false }
            } else {
                guard r[k] - 0.5 <= next[k] - inset[k], back[k] - 0.5 <= old[k] - inset[k] else { return false }
            }
        }
        guard clip.radii != nil else { return true }
        if dx == 0 && next == old { return clipAxisAlike(clip, both, horizontal: false) }
        if dy == 0 && next == old { return clipAxisAlike(clip, both, horizontal: true) }
        let original = CpuBootShade.Clip.of(b)
        return clipAxisAlike(clip, r, horizontal: false) && clipAxisAlike(clip, r, horizontal: true)
            && clipAxisAlike(original, back, horizontal: false) && clipAxisAlike(original, back, horizontal: true)
    }

    private static func layerSame(bins: CpuBootBin.Bins, prev: Prev, n: UInt32, m: UInt32, dx: Int32, dy: Int32) -> Bool {
        guard let p = bins.scope[n], let q = prev.bins.scope[m] else { return false }
        let layer = bins.layers[Int(p)], old = prev.bins.layers[Int(q)]
        var hole = old.hole
        if hole.w > 0 { hole += SIMD4(Float(dx), Float(dy), 0, 0) }
        return layer.show == old.show && layer.additive == old.additive && layer.blendMode == old.blendMode
            && layer.hole == hole && layer.bounds == old.bounds &+ SIMD4(dx, dy, dx, dy)
    }

    private static func layerCovers(scene: CpuBootScene, bins: CpuBootBin.Bins, n: UInt32,
                                    both: SIMD4<Float>, dx: Int32, dy: Int32) -> Bool {
        guard let p = bins.scope[n] else { return false }
        let layer = bins.layers[Int(p)]
        if layer.show != .render && !layer.show.isInlineCutout { return true }
        let clip = CpuBootShade.Clip.of(scene.instances[Int(layer.begin)])
        let bounds = SIMD4<Float>(layer.bounds)
        return layer.hole.w <= 0
            && (dx == 0 || (bounds.x <= both.x && bounds.z >= both.z && clipAxisAlike(clip, both, horizontal: true)))
            && (dy == 0 || (bounds.y <= both.y && bounds.w >= both.w && clipAxisAlike(clip, both, horizontal: false)))
    }

    private static func axisAlike(_ i: RenderInstance, _ area: SIMD4<Float>, horizontal: Bool) -> Bool {
        let maximum = max(0, min(i.rect.z, i.rect.w) * 0.5)
        func reach(_ radius: Float) -> Float {
            radius < 0 ? cornerExtent(-min(-radius, maximum)) : min(radius, maximum)
        }
        let r = i.radii
        let extent = max(reach(r.x), reach(r.y), reach(r.z), reach(r.w))
        let margin: Float
        switch i.params.y {
        case KIND_RECT:
            guard i.uv.z >= 0, i.boxSlant == 0, !CpuBootShade.hasSides(i) else { return false }
            margin = extent + 4 * (max(i.params.x, 0) + max(i.params.z, 0.5)) + 4
        case KIND_SHADOW where !horizontal && i.uv.z <= 0:
            margin = extent + 6 * max(i.params.z, 0.01) + 1
        default: return false
        }
        let k = horizontal ? 0 : 1
        return area[k] + 0.5 >= i.rect[k] + margin && area[k + 2] - 0.5 <= i.rect[k] + i.rect[k + 2] - margin
            && clipAxisAlike(CpuBootShade.Clip.of(i), area, horizontal: horizontal)
    }

    private static func clipAxisAlike(_ clip: CpuBootShade.Clip, _ area: SIMD4<Float>, horizontal: Bool) -> Bool {
        let inset = clip.inset(), k = horizontal ? 0 : 1
        var near = inset[k], far = inset[k + 2]
        if let radii = clip.radii {
            let solid = CpuBootBin.Solid(edges: clip.rect, radii: radii, inset: 0.5)
            let bands = horizontal ? solid.hBands() : solid.bands()
            near = max(near, bands.0 + 1)
            far = max(far, bands.1 + 1)
        }
        return area[k] + 0.5 >= clip.rect[k] + near && area[k + 2] - 0.5 <= clip.rect[k + 2] - far
    }

    private static func flatOver(_ i: RenderInstance, _ area: SIMD4<Float>) -> Bool {
        guard i.params.y == KIND_RECT, let solid = CpuBootBin.interior(i) else { return false }
        return CpuBootBin.covers(solid, clip: CpuBootShade.Clip.of(i), r: area)
    }
    static func moveTiles(
        exec: any CpuBootExec,
        target: inout CpuBootTarget,
        size: (Int, Int),
        cols: UInt32,
        clean: [Bool],
        dx: Int32 = 0,
        dy: Int32
    ) {
        let sw = UInt32(size.0)
        let sh = UInt32(size.1)
        let rows = (sh + CpuBootBin.tileH - 1) / CpuBootBin.tileH
        let stride = target.stride
        let len = target.pixels.count

        if dx != 0 {
            // On the same scan line adjacent source and destination runs can
            // overlap. Copy runs back to front on each translated axis.
            target.pixels.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                for offset in 0..<size.1 {
                    let y = dy > 0 ? size.1 - 1 - offset : offset
                    let row = Int(UInt32(y) / CpuBootBin.tileH * cols)
                    var i = 0
                    func moved(_ step: Int) -> Bool {
                        clean[row + (dx > 0 ? Int(cols) - step - 1 : step)]
                    }
                    while i < Int(cols) {
                        if !moved(i) { i += 1; continue }
                        let first = i
                        repeat { i += 1 } while i < Int(cols) && moved(i)
                        let x0 = (dx > 0 ? Int(cols) - i : first) * Int(CpuBootBin.tileW)
                        let x1 = min(size.0, (dx > 0 ? Int(cols) - first : i) * Int(CpuBootBin.tileW))
                        let bytes = (x1 - x0) * 4
                        let src = (y - Int(dy)) * stride + (x0 - Int(dx)) * 4
                        let dst = y * stride + x0 * 4
                        precondition(src >= 0 && dst >= 0 && src + bytes <= len && dst + bytes <= len)
                        memmove(base.advanced(by: dst), base.advanced(by: src), bytes)
                    }
                }
            }
            return
        }
        final class ColumnCounter: @unchecked Sendable {
            let lock = NSLock()
            var nextCol: UInt32 = 0
            func take(_ maxCols: UInt32) -> UInt32? {
                lock.lock()
                defer { lock.unlock() }
                if nextCol >= maxCols { return nil }
                let tx = nextCol
                nextCol += 1
                return tx
            }
        }
        let counter = ColumnCounter()
        target.pixels.withUnsafeMutableBufferPointer { buf in
            let rawBase = UInt(bitPattern: buf.baseAddress)
            exec.run {
                guard let base = UnsafeMutablePointer<UInt8>(bitPattern: rawBase) else { return }
                while let tx = counter.take(cols) {
                    let x0 = tx * CpuBootBin.tileW
                    let x1 = min((tx + 1) * CpuBootBin.tileW, sw)
                    let bytes = Int(x1 - x0) * 4
                    @inline(__always)
                    func copyRow(_ y: UInt32) {
                        let src = (Int(y) - Int(dy)) * stride + Int(x0) * 4
                        let dst = Int(y) * stride + Int(x0) * 4
                        precondition(src >= 0 && dst >= 0 && src + bytes <= len && dst + bytes <= len)
                        memcpy(base.advanced(by: dst), base.advanced(by: src), bytes)
                    }
                    @inline(__always)
                    func moved(_ ty: UInt32) -> Bool { clean[Int(ty * cols + tx)] }
                    if dy > 0 {
                        for ty in (0..<rows).reversed() where moved(ty) {
                            let y0 = ty * CpuBootBin.tileH
                            let y1 = min((ty + 1) * CpuBootBin.tileH, sh)
                            for y in (y0..<y1).reversed() { copyRow(y) }
                        }
                    } else {
                        for ty in 0..<rows where moved(ty) {
                            let y0 = ty * CpuBootBin.tileH
                            let y1 = min((ty + 1) * CpuBootBin.tileH, sh)
                            for y in y0..<y1 { copyRow(y) }
                        }
                    }
                }
            }
        }
    }
}
