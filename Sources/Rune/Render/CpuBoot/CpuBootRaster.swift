import Foundation
#if os(Android)
import Android
#endif
import RuneRef
#if canImport(simd)
import simd
#endif

public protocol CpuBootExec: Sendable {
    var threads: Int { get }
    func run(_ job: @Sendable () -> Void)
}

/// An optional execution capability for persistent workers. One-shot and
/// caller-supplied executors can still implement just CpuBootExec.
protocol CpuBootIndexedExec: CpuBootExec {
    var rasterScratch: CpuBootRaster.ScratchPool { get }
    func runIndexed(_ job: @Sendable (Int) -> Void)
}

private extension CpuBootExec {
    func runWithScratch(_ work: @Sendable (CpuBootRaster.ScratchPool?, Int) -> Void) {
        if let indexed = self as? any CpuBootIndexedExec {
            indexed.runIndexed { work(indexed.rasterScratch, $0) }
        } else {
            run { work(nil, 0) }
        }
    }
}

/// Threads spawned for a single `CpuBoot.paint` call and joined before returning (`cpu_boot::raster::Spawn`).
public struct CpuBootSpawnExec: CpuBootExec {
    public let count: Int
    public var threads: Int {
        #if os(WASI)
        1
        #else
        max(1, count)
        #endif
    }

    public init(_ count: Int) {
        self.count = count
    }

    public func run(_ job: @Sendable () -> Void) {
        #if os(WASI)
        job()
        #else
        let n = threads
        if n <= 1 {
            job()
            return
        }
        DispatchQueue.concurrentPerform(iterations: n) { _ in
            job()
        }
        #endif
    }
}

/// CPU tile rasterizer (`cpu_boot/raster.rs`).
public enum CpuBootRaster {
    static let tilePx: Int = Int(CpuBootBin.tileW * CpuBootBin.tileH)

    @inline(__always)
    public static func f16(_ v: Float, _ rounding: HalfRounding) -> Float {
        BackdropPyramid.half(v, nearestEven: rounding == .nearestEven)
    }

    @inline(__always)
    public static func f16x4(_ v: SIMD4<Float>, _ rounding: HalfRounding) -> SIMD4<Float> {
        // The normal-value path keeps ten mantissa bits per lane without
        // requiring F16C (some Android x86 emulators misreport that feature).
        let bits = unsafeBitCast(v, to: SIMD4<UInt32>.self)
        let subnormal = ((bits & 0x7fff_ffff) .< 0x3880_0000) .& (bits .!= .zero)
        if any(subnormal) { return BackdropPyramid.half4(v, nearestEven: rounding == .nearestEven) }
        let adjusted = rounding == .nearestEven
            ? bits &+ (0xfff &+ ((bits &>> 13) & 1))
            : bits
        return unsafeBitCast(adjusted & 0xffff_e000, to: SIMD4<Float>.self)
    }

    fileprivate struct PowCache {
        var tables: [(UInt32, [Float], [Float]?)] = []
        static let maxTables = 16

        mutating func index(for exponent: Float) -> Int {
            let bits = exponent.bitPattern
            if let existing = tables.firstIndex(where: { $0.0 == bits }) {
                return existing
            }
            if tables.count == Self.maxTables {
                tables.removeFirst()
            }
            let values: [Float] = (0..<256).map { c in
                let f = Float(c) / 255.0
                return exponent == 1.0 ? f : powf(f, exponent)
            }
            tables.append((bits, values, nil))
            return tables.count - 1
        }

        mutating func lcdMeans(at index: Int, exponent: Float) -> [Float] {
            if let table = tables[index].2 { return table }
            // Match the shader's sum / 3 / 255 order even near byte ties.
            let table = (0...765).map { powf(Float($0) / 3 / 255, exponent) }
            tables[index].2 = table
            return table
        }
    }

    private struct Surface: @unchecked Sendable {
        let base: UnsafeMutablePointer<UInt8>
        let len: Int
        let stride: Int
        let linear: Bool

        @inline(__always)
        func at(_ x: UInt32, _ y: UInt32) -> Int {
            Int(y) * stride + Int(x) * 4
        }

        func fill(_ r: (UInt32, UInt32, UInt32, UInt32), _ px: (UInt8, UInt8, UInt8, UInt8)) {
            let count = Int(r.2 - r.0)
            for y in r.1..<r.3 {
                let offset = at(r.0, y)
                precondition(offset + count * 4 <= len)
                CpuBootBlend.fillRow(base, offset: offset, count: count, bgra: px)
            }
        }

        @inline(__always)
        func span(_ x0: UInt32, _ x1: UInt32, _ y: UInt32, _ c: SIMD4<Float>) {
            let count = Int(x1 - x0)
            let offset = at(x0, y)
            precondition(offset + count * 4 <= len)
            if linear {
                CpuBootBlend.overRowLinear(base, offset: offset, count: count, c: c)
            } else {
                CpuBootBlend.overRow(base, offset: offset, count: count, src: CpuBootBlend.PreSrc(c))
            }
        }

        @inline(__always)
        func blend(_ x: UInt32, _ y: UInt32, _ c: SIMD4<Float>) {
            let offset = at(x, y)
            precondition(offset + 4 <= len)
            if linear {
                CpuBootBlend.overRGBALinear(base, at: offset, c: c)
            } else {
                CpuBootBlend.overRGBA(base, at: offset, c: c)
            }
        }

        func replace(_ x: UInt32, _ y: UInt32, color: SIMD4<Float>, coverage: Float) {
            guard coverage * 255 > 0.5 else { return }
            let i = at(x, y)
            precondition(i + 4 <= len)
            if linear {
                let prior = SIMD4(CpuBootBlend.srgbToLinear(base[i + 2]), CpuBootBlend.srgbToLinear(base[i + 1]),
                                  CpuBootBlend.srgbToLinear(base[i]), Float(base[i + 3]) / 255)
                let c = CpuBootBlend.quantizeLinearColor(color * coverage + prior * (1 - coverage))
                (base[i], base[i + 1], base[i + 2], base[i + 3]) = c
            } else {
                let src = CpuBootBlend.PreSrc(color * coverage)
                let keep: Float = 1 - Float(CpuBootBlend.quantize(coverage * 255)) / 255
                for ch in 0..<4 {
                    base[i + ch] = CpuBootBlend.quantize(src.c255[ch] + Float(base[i + ch]) * keep)
                }
            }
        }

        func blendMode(_ x: UInt32, _ y: UInt32, _ c: SIMD4<Float>, mode: BlendMode) {
            let offset = at(x, y)
            precondition(offset + 4 <= len)
            var dst = SIMD4(base[offset], base[offset + 1], base[offset + 2], base[offset + 3])
            if linear {
                let d = SIMD4(CpuBootBlend.srgbToLinear(dst.z), CpuBootBlend.srgbToLinear(dst.y),
                              CpuBootBlend.srgbToLinear(dst.x), Float(dst.w) / 255)
                let result = CpuBootBlend.quantizeLinearColor(mode.blendPremulUnorm(src: c, dst: d))
                dst = SIMD4(result.0, result.1, result.2, result.3)
            } else {
                mode.blendBGRA8(dst: &dst, srcRGBA: c)
            }
            for i in 0..<4 { base[offset + i] = dst[i] }
        }

        @inline(__always)
        func blendLCD(_ x: UInt32, _ y: UInt32, _ c: SIMD4<Float>, _ k: SIMD3<Float>) {
            let offset = at(x, y)
            precondition(offset + 4 <= len)
            if linear {
                CpuBootBlend.overLCDLinear(base, at: offset, c: c, k: k)
            } else {
                CpuBootBlend.overLCD(base, at: offset, c: c, k: k)
            }
        }

        @inline(__always)
        func writeOpaque(_ x: UInt32, _ y: UInt32, _ c: SIMD4<Float>) {
            let offset = at(x, y)
            precondition(offset + 4 <= len)
            let q = linear ? CpuBootBlend.quantizeLinearColor(c) : CpuBootBlend.quantizeColor(c)
            base[offset] = q.0
            base[offset + 1] = q.1
            base[offset + 2] = q.2
            base[offset + 3] = q.3
        }
    }

    fileprivate final class Scratch {
        var px: [SIMD4<Float>]
        var additive: Bool = false
        var plan: Int = 0

        init() {
            self.px = [SIMD4<Float>](repeating: .zero, count: CpuBootRaster.tilePx)
        }
    }

    fileprivate struct Occluder {
        let n: UInt32
        let within: UInt32
        let solid: CpuBootBin.Solid
        let clip: CpuBootShade.Clip
        let r: (UInt32, UInt32, UInt32, UInt32)
    }

    fileprivate struct Ranges {
        static let maxRuns = 8
        struct Runs {
            var starts = SIMD8<UInt32>()
            var ends = SIMD8<UInt32>()

            subscript(i: Int) -> (UInt32, UInt32) {
                get { (starts[i], ends[i]) }
                set { starts[i] = newValue.0; ends[i] = newValue.1 }
            }
        }
        var runs = Runs()
        var len: Int = 0

        mutating func cut(_ a: UInt32, _ b: UInt32) {
            var next = Runs()
            var nextLen = 0
            for idx in 0..<len {
                let (x0, x1) = runs[idx]
                let p0 = (x0, min(x1, a))
                if p0.1 > p0.0 {
                    if nextLen == Self.maxRuns { return }
                    next[nextLen] = p0
                    nextLen += 1
                }
                let p1 = (max(x0, b), x1)
                if p1.1 > p1.0 {
                    if nextLen == Self.maxRuns { return }
                    next[nextLen] = p1
                    nextLen += 1
                }
            }
            runs = next
            len = nextLen
        }
    }

    fileprivate struct Segment {
        let y1: UInt32
        let solid: (UInt32, UInt32)
        let whole: (Float, Float)
        let vis: Ranges
    }

    @inline(__always)
    private static func rowFrom(_ v: Float) -> UInt32 {
        CpuBootShade.saturatingUInt32(ceilf(v - 0.5))
    }

    @inline(__always)
    private static func rowPast(_ v: Float) -> UInt32 {
        CpuBootShade.saturatingUInt32(floorf(v - 0.5) + 1)
    }

    private static func solidBreaks(_ s: CpuBootBin.Solid, _ out: inout [UInt32]) {
        let (top, bottom) = s.bands()
        out.append(rowFrom(s.edges.y + s.inset))
        out.append(rowFrom(s.edges.y + top))
        out.append(rowPast(s.edges.w - bottom))
        out.append(rowPast(s.edges.w - s.inset))
    }

    private static func clipBreaks(_ c: CpuBootShade.Clip, _ out: inout [UInt32]) {
        let inset = c.inset()
        out.append(rowFrom(c.rect.y + inset.y))
        out.append(rowPast(c.rect.w - inset.w))
        if let radii = c.radii {
            let (top, bottom) = CpuBootBin.Solid(edges: c.rect, radii: radii, inset: 0.5).bands()
            out.append(rowFrom(c.rect.y + top))
            out.append(rowPast(c.rect.w - bottom))
        }
    }

    private static func centres(_ span: (Float, Float), _ x0: UInt32, _ x1: UInt32) -> (UInt32, UInt32) {
        if !(span.0 <= span.1) { return (x1, x1) }
        let fx0 = Float(x0)
        let fx1 = Float(x1)
        let a = UInt32(min(max(ceilf(span.0 - 0.5), fx0), fx1))
        let b = UInt32(min(max(floorf(span.1 - 0.5) + 1.0, Float(a)), fx1))
        return (a, b)
    }

    @inline(__always)
    private static func holeAlpha(_ p: SIMD2<Float>, _ h: SIMD4<Float>) -> Float {
        if h.w <= 0.0 { return 1.0 }
        let dx = p.x - h.x
        let dy = p.y - h.y
        return min(max(((sqrtf(dx * dx + dy * dy) - (h.z + h.w) * 0.5) / max(h.w - h.z, 1.0)) + 0.5, 0.0), 1.0)
    }

    /// Upright premultiplied BGRA8 buffer prerendered for a 90°-turned layer (`cpu_boot/raster/turn.rs`, `#2213`).
    struct TurnedBuffer: Sendable {
        let target: SIMD4<Int32>
        let pixels: [UInt8]
    }

    struct ScratchStats {
        let slots: Int
        var populated = 0
        var retainedBytes = 0
        var layers = 0
        var hits = 0
        var misses = 0
    }

    /// Only reusable allocations cross the end of a phase. Scene references,
    /// surface pointers and draw state stay in the short-lived tile painter.
    fileprivate struct WorkerScratch {
        var powers = PowCache()
        var layers: [Scratch] = []
        var occluders: [Occluder] = []
        var active: [Int] = []
        var rowMasks: [UInt32] = []
        var breaks: [UInt32] = []
        var segments: [Segment] = []

        mutating func bound(layers count: Int) {
            if layers.capacity > count * 2 || layers.count > count {
                layers = layers.prefix(count).map { $0 }
            }
            Self.reset(&occluders, capacity: 64)
            Self.reset(&active, capacity: 64)
            Self.reset(&rowMasks, capacity: 64)
            Self.reset(&breaks, capacity: 128)
            Self.reset(&segments, capacity: 64)
        }

        private static func reset<T>(_ values: inout [T], capacity: Int) {
            if values.capacity > capacity { values = [] }
            else { values.removeAll(keepingCapacity: true) }
        }

        var retainedBytes: Int {
            var total = layers.capacity * MemoryLayout<Scratch>.stride
            for layer in layers { total += layer.px.capacity * MemoryLayout<SIMD4<Float>>.stride }
            for table in powers.tables {
                total += (table.1.capacity + (table.2?.capacity ?? 0)) * MemoryLayout<Float>.stride
            }
            total += occluders.capacity * MemoryLayout<Occluder>.stride
            total += active.capacity * MemoryLayout<Int>.stride
            total += rowMasks.capacity * MemoryLayout<UInt32>.stride
            total += breaks.capacity * MemoryLayout<UInt32>.stride
            total += segments.capacity * MemoryLayout<Segment>.stride
            return total
        }
    }

    final class ScratchPool: @unchecked Sendable {
        private let lock = NSLock()
        private var slots: [WorkerScratch?]
        private var hits = 0
        private var misses = 0
        let blur = BackdropPyramid.Scratch()
        let maskFill = CpuBootFillScratch()

        init(threads: Int) {
            slots = Array(repeating: nil, count: max(1, threads))
        }

        fileprivate func take(_ slot: Int) -> WorkerScratch {
            lock.lock()
            defer { lock.unlock() }
            guard slots.indices.contains(slot) else { return WorkerScratch() }
            guard let value = slots[slot] else {
                misses &+= 1
                return WorkerScratch()
            }
            slots[slot] = nil
            hits &+= 1
            return value
        }

        fileprivate func store(_ slot: Int, _ value: consuming WorkerScratch) {
            value.bound(layers: 2)
            lock.lock()
            defer { lock.unlock() }
            if slots.indices.contains(slot) { slots[slot] = value }
        }

        func trim() {
            blur.trimUnused()
            maskFill.trimUnused()
            lock.lock()
            defer { lock.unlock() }
            for i in slots.indices { slots[i]?.bound(layers: 1) }
        }

        func giveBack(all: Bool) {
            blur.releaseAll()
            maskFill.releaseAll()
            lock.lock()
            defer { lock.unlock() }
            for i in slots.indices where slots[i] != nil {
                slots[i] = all ? nil : WorkerScratch()
            }
        }

        var stats: ScratchStats {
            lock.lock()
            defer { lock.unlock() }
            var result = ScratchStats(slots: slots.count, hits: hits, misses: misses)
            for case let scratch? in slots {
                result.populated += 1
                result.layers += scratch.layers.count
                result.retainedBytes += scratch.retainedBytes
            }
            return result
        }
    }

    private struct TilePainter {
        mutating func exchange(_ value: inout WorkerScratch) {
            swap(&powCache, &value.powers)
            swap(&layers, &value.layers)
            swap(&occ, &value.occluders)
            swap(&active, &value.active)
            swap(&rowMasks, &value.rowMasks)
            swap(&breaks, &value.breaks)
            swap(&segs, &value.segments)
        }

        let scene: CpuBootScene
        let bins: CpuBootBin.Bins
        let surface: Surface
        var stats: CpuBootReport = CpuBootReport()
        var powCache = PowCache()
        var layers: [Scratch] = []
        var depth: Int = 0
        var tile: (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0)
        var occ: [Occluder] = []
        var active: [Int] = []
        var rowMasks: [UInt32] = []
        var nextOccluder = 0
        var currentN: UInt32 = 0
        var breaks: [UInt32] = []
        var segs: [Segment] = []
        let blurred: [CpuBootBackdrop.Blurred?]
        let turned: [TurnedBuffer?]
        let cached: [CpuLayerRef: CpuLayerBitmap]

        func tileRect(tx: UInt32, ty: UInt32) -> (UInt32, UInt32, UInt32, UInt32) {
            let w = UInt32(scene.size.0)
            let h = UInt32(scene.size.1)
            return (
                tx * CpuBootBin.tileW,
                ty * CpuBootBin.tileH,
                min((tx + 1) * CpuBootBin.tileW, w),
                min((ty + 1) * CpuBootBin.tileH, h)
            )
        }

        mutating func collectOccluders(_ list: ArraySlice<UInt32>) {
            occ.removeAll(keepingCapacity: true)
            for n in list {
                let idx = Int(n)
                let within = bins.within[idx]
                // Inside a PlusLighter layer every primitive adds to what came before it; an opaque
                // box never hides an earlier sibling (`#1228`).
                if within != CpuBootBin.topLayer && bins.layers[Int(within)].additive { continue }
                let i = scene.instances[idx]
                guard let solid = CpuBootBin.opaqueBox(i) else { continue }
                let b = bins.bounds[idx]
                let rx0 = max(UInt32(max(0, b.x)), tile.0)
                let ry0 = max(UInt32(max(0, b.y)), tile.1)
                let rx1 = min(UInt32(max(0, b.z)), tile.2)
                let ry1 = min(UInt32(max(0, b.w)), tile.3)
                if rx1 > rx0 && ry1 > ry0 {
                    occ.append(Occluder(n: n, within: within, solid: solid, clip: CpuBootShade.Clip.ofStops(i, scene.fadeStops), r: (rx0, ry0, rx1, ry1)))
                }
            }
            // Occlusion is optional. Retain the largest candidates in an
            // overloaded tile, preferring later paints when areas tie.
            if occ.count > 32 {
                occ.sort {
                    let left = ($0.r.2 - $0.r.0) * ($0.r.3 - $0.r.1)
                    let right = ($1.r.2 - $1.r.0) * ($1.r.3 - $1.r.1)
                    return left == right ? $0.n > $1.n : left > right
                }
                occ.removeLast(occ.count - 32)
                occ.sort { $0.n < $1.n }
            }
            nextOccluder = 0
            rowMasks.removeAll(keepingCapacity: true)
            rowMasks.append(contentsOf: repeatElement(0, count: occ.count))
            var mask: UInt32 = 0
            for k in occ.indices.reversed() {
                mask |= rowMask(occ[k].r)
                rowMasks[k] = mask
            }
        }

        private func rowMask(_ r: (UInt32, UInt32, UInt32, UInt32)) -> UInt32 {
            let start = r.1 - tile.1, end = r.3 - tile.1
            return (UInt32.max << start) & ~(UInt32.max << end)
        }

        mutating func computeSegments(
            _ r: (UInt32, UInt32, UInt32, UInt32),
            solid: CpuBootBin.Solid?,
            clip: CpuBootShade.Clip
        ) {
            breaks.removeAll(keepingCapacity: true)
            breaks.append(r.1)
            breaks.append(r.3)
            if let solid { solidBreaks(solid, &breaks) }
            clipBreaks(clip, &breaks)

            while nextOccluder < occ.count && occ[nextOccluder].n <= currentN { nextOccluder += 1 }
            active.removeAll(keepingCapacity: true)
            if nextOccluder < occ.count && rowMasks[nextOccluder] & rowMask(r) != 0 {
                let within = bins.within[Int(currentN)]
                for idx in nextOccluder..<occ.count {
                    let o = occ[idx]
                    if o.within == within && o.r.1 < r.3 && o.r.3 > r.1 && o.r.0 < r.2 && o.r.2 > r.0 {
                        active.append(idx)
                        breaks.append(o.r.1)
                        breaks.append(o.r.3)
                        solidBreaks(o.solid, &breaks)
                        clipBreaks(o.clip, &breaks)
                    }
                }
            }
            if active.isEmpty && clip.radii == nil && clip.rect.z > clip.rect.x && clip.rect.w > clip.rect.y {
                let first = Float(r.1) + 0.5, last = Float(r.3 - 1) + 0.5
                let inset = clip.inset()
                if first >= clip.rect.y + inset.y && last <= clip.rect.w - inset.w {
                    let whole = (clip.rect.x + inset.x, clip.rect.z - inset.z)
                    let inside: (UInt32, UInt32)?
                    if let solid {
                        if solid.radii == .zero && first - solid.edges.y >= solid.inset
                            && solid.edges.w - last >= solid.inset {
                            inside = centres(CpuBootBin.intersect((solid.edges.x + solid.inset,
                                                                 solid.edges.z - solid.inset), whole), r.0, r.2)
                        } else {
                            inside = nil
                        }
                    } else {
                        inside = (r.2, r.2)
                    }
                    if let inside {
                        var visible = Ranges()
                        visible.runs[0] = (r.0, r.2)
                        visible.len = 1
                        segs.removeAll(keepingCapacity: true)
                        segs.append(Segment(y1: r.3, solid: inside, whole: whole, vis: visible))
                        return
                    }
                }
            }

            breaks.removeAll { $0 < r.1 || $0 > r.3 }
            breaks.sort()
            var unique = 0
            for i in breaks.indices where unique == 0 || breaks[unique - 1] != breaks[i] {
                breaks[unique] = breaks[i]
                unique += 1
            }
            breaks.removeLast(breaks.count - unique)

            segs.removeAll(keepingCapacity: true)
            guard breaks.count >= 2 else { return }
            for w in 0..<(breaks.count - 1) {
                let ya = breaks[w]
                let yb = breaks[w + 1]
                let pa = Float(ya) + 0.5
                let pb = Float(yb - 1) + 0.5
                let whole = CpuBootBin.intersect(CpuBootBin.clipSpan(clip, y: pa), CpuBootBin.clipSpan(clip, y: pb))
                let inside: (Float, Float)
                if let solid {
                    inside = CpuBootBin.intersect(
                        CpuBootBin.intersect(solid.span(at: pa), solid.span(at: pb)),
                        whole
                    )
                } else {
                    inside = CpuBootBin.emptySpan
                }
                var vis = Ranges()
                vis.runs[0] = (r.0, r.2)
                vis.len = 1
                for idx in active {
                    let o = occ[idx]
                    guard o.r.1 <= ya && o.r.3 >= yb else { continue }
                    let covered = CpuBootBin.intersect(
                        CpuBootBin.intersect(o.solid.span(at: pa), o.solid.span(at: pb)),
                        CpuBootBin.intersect(CpuBootBin.clipSpan(o.clip, y: pa), CpuBootBin.clipSpan(o.clip, y: pb))
                    )
                    let (ca, cb) = centres(covered, o.r.0, o.r.2)
                    if cb > ca { vis.cut(ca, cb) }
                    if vis.len == 0 { break }
                }
                segs.append(Segment(y1: yb, solid: centres(inside, r.0, r.2), whole: whole, vis: vis))
            }
        }

        @inline(__always)
        func slot(_ x: UInt32, _ y: UInt32) -> Int {
            Int((y - tile.1) * CpuBootBin.tileW + (x - tile.0))
        }

        @inline(__always)
        mutating func put(_ x: UInt32, _ y: UInt32, _ c: SIMD4<Float>) {
            if depth == 0 {
                if surface.linear {
                    if c.x <= 0.0 && c.y <= 0.0 && c.z <= 0.0 && c.w <= 0.0 { return }
                } else if max(max(c.x, c.y), max(c.z, c.w)) * 255.0 <= 0.5 {
                    return
                }
                surface.blend(x, y, c)
                return
            }
            let s = slot(x, y)
            let top = layers[depth - 1]
            let d = top.px[s]
            let half = scene.half
            let c16 = f16x4(c, half)
            let k: Float = top.additive ? 1.0 : (1.0 - c16.w)
            top.px[s] = f16x4(c16 + d * k, half)
        }

        mutating func putMode(_ x: UInt32, _ y: UInt32, _ color: SIMD4<Float>, mode: BlendMode) {
            if mode.isNormal { put(x, y, color); return }
            if depth == 0 {
                if mode.preservesTransparentSource && color == .zero { return }
                surface.blendMode(x, y, color, mode: mode)
            } else {
                let s = slot(x, y)
                let top = layers[depth - 1]
                let out = mode.blendPremulF32(src: f16x4(color, scene.half), dst: top.px[s])
                top.px[s] = f16x4(out, scene.half)
            }
        }

        mutating func putSpan(_ x0: UInt32, _ x1: UInt32, _ y: UInt32, _ c: SIMD4<Float>) {
            if x1 <= x0 { return }
            stats.spanPx += UInt64(x1 - x0)
            if depth == 0 {
                surface.span(x0, x1, y, c)
                return
            }
            let half = scene.half
            let c16 = f16x4(c, half)
            let top = layers[depth - 1]
            let rowStart = Int((y - tile.1) * CpuBootBin.tileW)
            let startIdx = rowStart + Int(x0 - tile.0)
            let endIdx = rowStart + Int(x1 - tile.0)
            if c16.w == 1.0 && !top.additive {
                for idx in startIdx..<endIdx {
                    top.px[idx] = c16
                }
                return
            }
            let k: Float = top.additive ? 1.0 : (1.0 - c16.w)
            for idx in startIdx..<endIdx {
                top.px[idx] = f16x4(c16 + top.px[idx] * k, half)
            }
        }

        mutating func draw(_ n: UInt32, _ r: (UInt32, UInt32, UInt32, UInt32)) {
            let i = scene.instances[Int(n)]
            currentN = n
            if i.params.y == KIND_LAYER {
                openLayer(n)
                return
            }
            if i.params.y == KIND_LAYER_END {
                if let plan = bins.scope[n], case let .inlineCutout(slot) = bins.layers[Int(plan)].show {
                    drawInlineCutout(bins.inlineCutouts[slot], r)
                } else if let plan = bins.scope[n], let ref = bins.layers[Int(plan)].cacheRef {
                    drawCached(bins.layers[Int(plan)], ref, r)
                } else if let plan = bins.scope[n], bins.layers[Int(plan)].turn != nil {
                    drawTurned(plan: Int(plan), r: r)
                } else {
                    closeLayer(r)
                }
                return
            }
            let clip = CpuBootShade.Clip.ofStops(i, scene.fadeStops)
            let kind = UInt32(i.params.y)
            switch kind {
            case 2:
                drawGlyph(i, r, clip)
            case 7:
                drawImage(i, r, clip)
            case 0, 4:
                drawShaded(i, kind: kind, r: r, clip: clip, solid: CpuBootBin.interior(i))
            case 1:
                drawShadow(i, r: r, clip: clip)
            case 11:
                let solid = CpuBootBin.Solid(
                    edges: SIMD4<Float>(i.rect.x, i.rect.y, i.rect.x + i.rect.z, i.rect.y + i.rect.w),
                    radii: i.radii,
                    inset: max(i.params.z, 0.5)
                )
                drawShaded(i, kind: 11, r: r, clip: clip, solid: i.boxSlant == 0 ? solid : nil)
            case 5:
                drawShape(CpuBootSegment(i), i, kind: kind, r: r, clip: clip)
            case 6:
                drawShape(CpuBootTriangle(i), i, kind: kind, r: r, clip: clip)
            case 3 where i.params.z >= ShaderConstants.INSET_SHARP_SIGMA:
                drawShadow(i, r: r, clip: clip, inset: true)
            case 3, 10:
                drawShaded(i, kind: kind, r: r, clip: clip, solid: nil)
            case 12:
                if let rect = i.effectFallbackRect(srgb: scene.srgbBlend) {
                    drawShaded(rect, kind: 0, r: r, clip: clip, solid: CpuBootBin.interior(rect))
                }
            case 13:
                drawBackdrop(i, r: r, clip: clip)
            default:
                break
            }
        }

        mutating func openLayer(_ n: UInt32) {
            guard let plan = bins.scope[n] else { return }
            let l = bins.layers[Int(plan)]
            if l.show != .render { return }
            if layers.count == depth {
                layers.append(Scratch())
            }
            let s = layers[depth]
            for idx in 0..<s.px.count { s.px[idx] = .zero }
            s.additive = l.additive
            s.plan = Int(plan)
            depth += 1
        }

        mutating func closeLayer(_ r: (UInt32, UInt32, UInt32, UInt32)) {
            if depth == 0 { return }
            depth -= 1
            let topLayer = layers[depth]
            let l = bins.layers[topLayer.plan]
            let begin = scene.instances[Int(l.begin)]
            let clip = CpuBootShade.Clip.ofStops(begin, scene.fadeStops)
            let opacity = begin.fill.w
            computeSegments(r, solid: nil, clip: clip)
            var k = 0
            for y in r.1..<r.3 {
                let py = Float(y) + 0.5
                while segs[k].y1 <= y { k += 1 }
                let seg = segs[k]
                let whole = seg.whole
                let (fa, fb) = (l.blendMode.isNormal && !l.additive && l.hole.w <= 0.0) ? centres(whole, r.0, r.2) : (r.2, r.2)
                for runIdx in 0..<seg.vis.len {
                    let (va, vb) = seg.vis.runs[runIdx]
                    let a = max(fa, va)
                    let b = min(fb, vb)
                    if b <= a { continue }
                    let at = slot(a, y)
                    let count = Int(b - a)
                    if depth == 0 {
                        let dstOffset = surface.at(a, y)
                        topLayer.px.withUnsafeBufferPointer { buf in
                            if let basePtr = buf.baseAddress {
                                if surface.linear {
                                    CpuBootBlend.compositeRowByLinear(
                                        surface.base,
                                        offset: dstOffset,
                                        src: basePtr.advanced(by: at),
                                        count: count,
                                        opacity: opacity
                                    )
                                } else {
                                    CpuBootBlend.compositeRowBy(
                                        surface.base,
                                        offset: dstOffset,
                                        src: basePtr.advanced(by: at),
                                        count: count,
                                        opacity: opacity
                                    )
                                }
                            }
                        }
                        continue
                    }
                    let parent = layers[depth - 1]
                    for idx in 0..<count {
                        let s = topLayer.px[at + idx]
                        if s == .zero { continue }
                        let c = opacity == 1.0 ? s : (s * opacity)
                        if c.w == 1.0 && !parent.additive && opacity == 1.0 {
                            parent.px[at + idx] = c
                            continue
                        }
                        if c == .zero { continue }
                        let c16 = f16x4(c, scene.half)
                        let factor: Float = parent.additive ? 1.0 : (1.0 - c16.w)
                        parent.px[at + idx] = f16x4(c16 + parent.px[at + idx] * factor, scene.half)
                    }
                }
                for runIdx in 0..<seg.vis.len {
                    let (va, vb) = seg.vis.runs[runIdx]
                    for x in va..<vb where x < fa || x >= fb {
                        var s = topLayer.px[slot(x, y)]
                        if l.blendMode.preservesTransparentSource && s == .zero { continue }
                        let px = Float(x) + 0.5
                        if l.additive {
                            s = SIMD4<Float>(
                                min(max(s.x, 0.0), 1.0),
                                min(max(s.y, 0.0), 1.0),
                                min(max(s.z, 0.0), 1.0),
                                min(max(s.w, 0.0), 1.0)
                            )
                        }
                        let a = (px >= whole.0 && px <= whole.1) ? 1.0 : clip.alpha(SIMD2<Float>(px, py))
                        let h = holeAlpha(SIMD2<Float>(px, py), l.hole)
                        if l.blendMode.isNormal && depth == 0 && s.w == 1.0 && opacity == 1.0 && a == 1.0 && h == 1.0 {
                            surface.writeOpaque(x, y, s)
                            continue
                        }
                        let c = s * (opacity * a * h)
                        if c != .zero || !l.blendMode.preservesTransparentSource { putMode(x, y, c, mode: l.blendMode) }
                    }
                }
            }
        }

        @inline(__always)
        mutating func drawShapeEdge<Shape: CpuBootPreparedShape>(
            _ shape: Shape, x: UInt32, y: UInt32, py: Float,
            fill: SIMD4<Float>, whole: (Float, Float), clip: CpuBootShade.Clip
        ) {
            let px = Float(x) + 0.5
            let coverage = shape.coverage(px, py)
            if coverage == 0 { return }
            let color = fill * coverage
            if color == .zero { return }
            let alpha = px >= whole.0 && px <= whole.1 ? 1 : clip.alpha([px, py])
            stats.shadedPx += 1
            if alpha > 0 { put(x, y, color * alpha) }
        }

        mutating func drawShape<Shape: CpuBootPreparedShape>(
            _ prepared: Shape?, _ i: RenderInstance, kind: UInt32,
            r: (UInt32, UInt32, UInt32, UInt32), clip: CpuBootShade.Clip
        ) {
            guard let shape = prepared else {
                drawShaded(i, kind: kind, r: r, clip: clip, solid: nil)
                return
            }
            if shape.empty { return }
            computeSegments(r, solid: nil, clip: clip)
            var k = 0
            for y in r.1..<r.3 {
                while segs[k].y1 <= y { k += 1 }
                let seg = segs[k]
                if seg.vis.len == 0 { continue }
                let py = Float(y) + 0.5
                let row = shape.row(py, r.0, r.2, seg.whole)
                if row.visible.0 >= row.visible.1 { continue }
                for index in 0..<seg.vis.len {
                    let visible = seg.vis.runs[index]
                    let lo = max(visible.0, row.visible.0), hi = min(visible.1, row.visible.1)
                    if hi <= lo { continue }
                    let a = min(max(row.inside.0, lo), hi), b = min(max(row.inside.1, lo), hi)
                    for x in lo..<a {
                        drawShapeEdge(shape, x: x, y: y, py: py, fill: i.fill, whole: seg.whole, clip: clip)
                    }
                    putSpan(a, b, y, i.fill * row.alpha)
                    for x in b..<hi {
                        drawShapeEdge(shape, x: x, y: y, py: py, fill: i.fill, whole: seg.whole, clip: clip)
                    }
                }
            }
        }

        mutating func drawShaded(
            _ i: RenderInstance,
            kind: UInt32,
            r: (UInt32, UInt32, UInt32, UInt32),
            clip: CpuBootShade.Clip,
            solid: CpuBootBin.Solid?
        ) {
            let gradientRow = kind == 4 && i.params.x <= 0.0
            computeSegments(r, solid: solid, clip: clip)
            var k = 0
            for y in r.1..<r.3 {
                let py = Float(y) + 0.5
                while segs[k].y1 <= y { k += 1 }
                let seg = segs[k]
                let whole = seg.whole
                let (ia, ib) = seg.solid
                let c: SIMD4<Float>
                if gradientRow {
                    let t = min(max((py - i.rect.y) / max(i.rect.w, 1.0), 0.0), 1.0)
                    c = CpuBootShade.mix4(i.fill, i.uv, t)
                } else {
                    c = i.fill
                }
                if kind == 11 && CpuBootShade.linearRowOutside(i, py: py, x0: Float(r.0) + 0.5, x1: Float(r.2) - 0.5) {
                    continue
                }
                for runIdx in 0..<seg.vis.len {
                    let (va, vb) = seg.vis.runs[runIdx]
                    let leftEnd = min(max(ia, va), vb)
                    for x in va..<leftEnd {
                        shadePixel(i, kind: kind, clip: clip, whole: whole, x: x, y: y)
                    }
                    if kind == 11 {
                        let midStart = max(ia, va)
                        let midEnd = min(ib, vb)
                        if midStart < midEnd {
                            for x in midStart..<midEnd {
                                let rc = CpuBootShade.radial(i, p: SIMD2<Float>(Float(x) + 0.5, py), inside: true)
                                if rc != .zero { put(x, y, rc) }
                            }
                        }
                    } else {
                        putSpan(max(ia, va), min(ib, vb), y, c)
                    }
                    let rightStart = min(max(ib, va), vb)
                    for x in rightStart..<vb {
                        shadePixel(i, kind: kind, clip: clip, whole: whole, x: x, y: y)
                    }
                }
            }
        }

        /// A cache marker stores an upright image of its full bounds. Composite
        /// only visible spans, retaining fractional coverage on both clip edges.
        mutating func drawCached(_ layer: CpuBootBin.PlannedLayer, _ ref: CpuLayerRef,
                                 _ r: (UInt32, UInt32, UInt32, UInt32)) {
            guard let bitmap = cached[ref] else { return }
            let begin = scene.instances[Int(layer.begin)]
            let rect = begin.rect
            let opacity = min(1, max(0, begin.fill.w))
            guard opacity > 0, rect.z > 0, rect.w > 0 else { return }
            let clip = CpuBootShade.Clip.ofStops(begin, scene.fadeStops)
            let exact = rect.x.rounded() == rect.x && rect.y.rounded() == rect.y
                && rect.z == Float(ref.width) && rect.w == Float(ref.height)
            let scaleX = Float(ref.width) / rect.z, scaleY = Float(ref.height) / rect.w
            let stride = ref.width * 4
            computeSegments(r, solid: nil, clip: clip)
            var k = 0
            for y in r.1..<r.3 {
                let py = Float(y) + 0.5
                let dy = py - rect.y
                guard dy >= 0, dy < rect.w else { continue }
                while segs[k].y1 <= y { k += 1 }
                let seg = segs[k]
                let (fa, fb) = centres(seg.whole, r.0, r.2)
                let localY = dy * scaleY - 0.5
                let baseY = floorf(min(Float(ref.height - 1), max(-1, localY)))
                let fy = min(1, max(0, localY - baseY))
                let row0 = max(0, Int(baseY)) * stride
                let row1 = min(ref.height - 1, Int(baseY) + 1) * stride
                for run in 0..<seg.vis.len {
                    let (va, vb) = seg.vis.runs[run]
                    let left = max(va, fa), right = min(vb, fb)
                    let blit = exact && depth == 0 && !surface.linear && right > left
                    if blit {
                        let src = row0 + (Int(left) - Int(rect.x)) * 4
                        let dst = surface.at(left, y)
                        let count = Int(right - left)
                        precondition(dst + count * 4 <= surface.len && src >= 0 && src + count * 4 <= bitmap.pixels.count)
                        bitmap.pixels.withUnsafeBufferPointer { pixels in
                            CpuBootBlend.overBGRA8(surface.base + dst, src: pixels.baseAddress! + src,
                                                  count: count, opacity: opacity, opaque: bitmap.opaque)
                        }
                        stats.spanPx += UInt64(count)
                        if left == va && right == vb { continue }
                    }
                    for x in va..<vb {
                        if blit && left <= x && x < right { continue }
                        let px = Float(x) + 0.5
                        let dx = px - rect.x
                        guard dx >= 0, dx < rect.z else { continue }
                        let alpha = (fa <= x && x < fb ? 1 : clip.alpha(SIMD2(px, py))) * opacity
                        if alpha <= 0 { continue }
                        let color = exact ? bitmap.texel(row0 + Int(dx) * 4)
                            : bitmap.sampleBilinear(x: dx * scaleX - 0.5, row0: row0, row1: row1, fy: fy, maxX: ref.width - 1)
                        if color != .zero { put(x, y, color * (alpha / 255)) }
                        stats.shadedPx += 1
                    }
                }
            }
        }

        /// Composites a prerendered 90°-turned layer over `r` (`raster/turn.rs::turned`, `#2213`).
        mutating func drawTurned(plan: Int, r: (UInt32, UInt32, UInt32, UInt32)) {
            guard plan < turned.count, let t = turned[plan] else { return }
            let l = bins.layers[plan]
            guard let turn = l.turn else { return }
            let begin = scene.instances[Int(l.begin)]
            let clip = CpuBootShade.Clip.ofStops(begin, scene.fadeStops)
            let opacity = begin.fill.w
            let c = turn.cs.x
            let s = turn.cs.y
            let pivot = turn.pivot
            let w = Int(t.target.z - t.target.x)
            let h = Int(t.target.w - t.target.y)
            guard w > 0, h > 0 else { return }

            @inline(__always)
            func texel(_ x: Int, _ y: Int) -> SIMD4<Float> {
                if x < 0 || y < 0 || x >= w || y >= h { return .zero }
                let at = (y * w + x) * 4
                if surface.linear {
                    return SIMD4<Float>(
                        CpuBootBlend.srgbToLinear(t.pixels[at + 2]),
                        CpuBootBlend.srgbToLinear(t.pixels[at + 1]),
                        CpuBootBlend.srgbToLinear(t.pixels[at + 0]),
                        Float(t.pixels[at + 3]) / 255.0
                    )
                }
                return SIMD4<Float>(
                    Float(t.pixels[at + 2]) / 255.0,
                    Float(t.pixels[at + 1]) / 255.0,
                    Float(t.pixels[at + 0]) / 255.0,
                    Float(t.pixels[at + 3]) / 255.0
                )
            }

            for y in r.1..<r.3 {
                for x in r.0..<r.2 {
                    let p = SIMD2<Float>(Float(x) + 0.5, Float(y) + 0.5)
                    let qx = p.x - pivot.x
                    let qy = p.y - pivot.y
                    let lx = pivot.x + c * qx + s * qy - Float(t.target.x) - 0.5
                    let ly = pivot.y + c * qy - s * qx - Float(t.target.y) - 0.5
                    let bxF = floorf(lx)
                    let byF = floorf(ly)
                    let fx = lx - bxF
                    let fy = ly - byF
                    let bx = Int(bxF)
                    let by = Int(byF)
                    let top = CpuBootShade.mix4(texel(bx, by), texel(bx + 1, by), fx)
                    let bot = CpuBootShade.mix4(texel(bx, by + 1), texel(bx + 1, by + 1), fx)
                    let color = CpuBootShade.mix4(top, bot, fy)
                    if l.blendMode.preservesTransparentSource && color == .zero { continue }
                    let a = opacity * clip.alpha(p) * holeAlpha(p, l.hole)
                    let out = color * a
                    if out != .zero || !l.blendMode.preservesTransparentSource { putMode(x, y, out, mode: l.blendMode) }
                }
            }
        }

        /// A flat interval is proven using the same subtraction order as
        /// the scalar Gaussian. Rounding may disqualify an endpoint only.
        private func shadowFlatBounds(_ reach: Float, center: Float, shift: Float,
                                      whole: (Float, Float), from: UInt32, to: UInt32) -> (UInt32, UInt32) {
            let x = center + shift
            guard x.isFinite, reach.isFinite, reach >= 0, from < to else { return (to, to) }
            var (a, b) = centres(CpuBootBin.intersect((x - reach, x + reach), whole), from, to)
            func valid(_ n: UInt32) -> Bool {
                let px = Float(n) + 0.5
                return px >= whole.0 && px <= whole.1 && abs((px - center) - shift) <= reach
            }
            while a < b && !valid(a) { a += 1 }
            while b > a && !valid(b - 1) { b -= 1 }
            return (a, b)
        }

        mutating func drawShadow(_ i: RenderInstance, r: (UInt32, UInt32, UInt32, UInt32),
                                 clip: CpuBootShade.Clip, inset: Bool = false) {
            let half = SIMD2(i.rect.z, i.rect.w) * 0.5
            let center = SIMD2(i.rect.x, i.rect.y) + half
            let shift: Float = inset ? i.uv.x : 0
            let hasHole = !inset && i.uv.z > 0
            let hole = hasHole ? CpuBootShadowHole(i) : nil
            let solid = inset ? CpuBootShadowHole.outerInterior(i) : nil
            computeSegments(r, solid: solid, clip: clip)
            var k = 0
            var key: UInt64?
            var sums = SIMD64<Float>(repeating: .nan)
            for y in r.1..<r.3 {
                while segs[k].y1 <= y { k += 1 }
                let seg = segs[k]
                guard seg.vis.len > 0 else { continue }
                let py = Float(y) + 0.5
                let row = inset ? CpuBootShade.insetShadowRow(i, y: y, py: py)
                                : CpuBootShade.shadowRow(i, y: y, py: py)
                if !inset && row.step == 0 { continue }
                let rk = row.key()
                if key != rk {
                    key = rk
                    sums = SIMD64<Float>(repeating: .nan)
                }
                let zeroReach = row.zeroReach
                let (innerA, innerB, outerA, outerB): (UInt32, UInt32, UInt32, UInt32)
                if let hole {
                    if py >= hole.outer.y && py <= hole.outer.w {
                        (innerA, innerB) = centres(hole.interior.span(at: py), r.0, r.2)
                        let (a, b) = centres((hole.outer.x, hole.outer.z), r.0, r.2)
                        outerA = a > r.0 ? a - 1 : r.0
                        outerB = b < r.2 ? b + 1 : r.2
                    } else {
                        (innerA, innerB, outerA, outerB) = (r.2, r.2, r.2, r.2)
                    }
                } else {
                    (innerA, innerB, outerA, outerB) = (r.2, r.2, hasHole ? r.0 : r.2, r.2)
                }
                let (fa, fb): (UInt32, UInt32)
                let flat: SIMD4<Float>
                if inset && row.step == 0 {
                    (fa, fb) = seg.solid
                    flat = i.fill
                } else if let (reach, cov) = row.flat() {
                    (fa, fb) = shadowFlatBounds(reach, center: center.x, shift: shift, whole: seg.whole,
                                                 from: inset ? seg.solid.0 : r.0, to: inset ? seg.solid.1 : r.2)
                    flat = i.fill * (inset ? 1 - CpuBootShade.clamp01(cov) : cov)
                } else {
                    (fa, fb) = (r.2, r.2)
                    flat = .zero
                }
                let left = min(fb, outerA), right = max(fa, outerB)
                for run in 0..<seg.vis.len {
                    let (va, vb) = seg.vis.runs[run]
                    if flat != .zero {
                        if fa < left { putSpan(max(va, fa), min(vb, left), y, flat) }
                        if right < fb { putSpan(max(va, right), min(vb, fb), y, flat) }
                    }
                    for x in va..<vb {
                        if (x >= fa && x < left) || (x >= right && x < fb) || (x >= innerA && x < innerB) {
                            continue
                        }
                        let px = Float(x) + 0.5
                        let qx = px - center.x
                        var outer: Float = 1
                        if inset && (x < seg.solid.0 || x >= seg.solid.1) {
                            outer = CpuBootShade.boxCov(SIMD2(qx, py - center.y), half: half, radii: i.radii)
                            if outer == 0 { continue }
                        }
                        let dx = qx - shift
                        let cov: Float
                        if row.inside(dx) {
                            cov = CpuBootShade.shadowInside
                        } else if row.step == 0 || abs(dx) >= zeroReach {
                            cov = 0
                        } else {
                            let offset = Int(x - tile.0)
                            if sums[offset].isNaN { sums[offset] = row.sum(dx) }
                            cov = sums[offset]
                        }
                        let c: SIMD4<Float>
                        if inset {
                            c = i.fill * (outer * (1 - CpuBootShade.clamp01(cov)))
                        } else if x >= outerA && x < outerB {
                            c = CpuBootShade.shadowCov(i, row: row, px: px, cov: cov)
                        } else {
                            c = i.fill * cov
                        }
                        if c == .zero { continue }
                        let a = px >= seg.whole.0 && px <= seg.whole.1 ? 1 : clip.alpha(SIMD2(px, py))
                        stats.shadedPx += 1
                        if a > 0 { put(x, y, c * a) }
                    }
                }
            }
        }

        @inline(__always)
        mutating func shadePixel(
            _ i: RenderInstance,
            kind: UInt32,
            clip: CpuBootShade.Clip,
            whole: (Float, Float),
            x: UInt32,
            y: UInt32
        ) {
            let p = SIMD2<Float>(Float(x) + 0.5, Float(y) + 0.5)
            let c = CpuBootShade.boxes(i, kind: kind, p: p)
            if c == .zero { return }
            let a = (p.x >= whole.0 && p.x <= whole.1) ? 1.0 : clip.alpha(p)
            stats.shadedPx += 1
            if a > 0.0 { put(x, y, c * a) }
        }

        mutating func drawGlyph(_ i: RenderInstance, _ r: (UInt32, UInt32, UInt32, UInt32), _ clip: CpuBootShade.Clip) {
            if i.radii.w > 0.0 {
                drawOutline(i, r, clip)
                return
            }
            let pageIdx = Int(i.params.z)
            guard pageIdx >= 0 && pageIdx < scene.glyphPages.count else { return }
            let mask = scene.glyphPages[pageIdx]
            let size = scene.glyphSize(at: pageIdx)
            let pw = size.x, ph = size.y
            guard pw > 0 && ph > 0, mask.count >= pw * ph else { return }

            @inline(__always)
            func load(_ x: Int, _ y: Int) -> UInt8 {
                if x < 0 || y < 0 || x >= pw || y >= ph { return 0 }
                return mask[y * pw + x]
            }

            let e = i.params.w
            let turn = i.params.x
            let rotated = turn != 0.0
            let filtered = i.uv.z > 0.0 || rotated
            let lcdMode = !filtered && i.radii.x > 0.5
                ? (Int(exactly: floorf(i.radii.x + 0.5)) ?? 0) : 0
            let lcd = lcdMode >= 1
            let lcdVertical = lcdMode == 3 || lcdMode == 4
            let lcdBGR = lcdMode == 2 || lcdMode == 4
            let byChannel = lcd && scene.lcd && depth == 0 && scene.clear.w >= 1.0
            let lcdOriginX = Int(i.uv.x)
            let lcdOriginY = Int(i.uv.y)
            let lcdLogicalW = max(1, Int(ceilf(i.rect.z)))
            let lcdLogicalH = max(1, Int(ceilf(i.rect.w)))
            let lcdTileW = lcdVertical ? lcdLogicalW : lcdLogicalW * 3
            let lcdTileH = lcdVertical ? lcdLogicalH * 3 : lcdLogicalH
            let lcdLoX = min(max(lcdOriginX, 0), pw - 1)
            let lcdHiX = min(max(lcdOriginX + lcdTileW - 1, lcdLoX), pw - 1)
            let lcdLoY = min(max(lcdOriginY, 0), ph - 1)
            let lcdHiY = min(max(lcdOriginY + lcdTileH - 1, lcdLoY), ph - 1)
            if lcd && (lcdOriginX >= pw || lcdOriginY >= ph || lcdOriginX + lcdTileW <= 0 || lcdOriginY + lcdTileH <= 0) {
                return
            }
            @inline(__always)
            func loadLCD(_ x: Int, _ y: Int) -> UInt8 {
                let cx = min(max(x, lcdLoX), lcdHiX)
                let cy = min(max(y, lcdLoY), lcdHiY)
                return mask[cy * pw + cx]
            }
            let sVal = sinf(turn)
            let cVal = cosf(turn)
            let centre = SIMD2<Float>(i.rect.x + i.rect.z * 0.5, i.rect.y + i.rect.w * 0.5)
            let span = i.uv.z > 0.0 ? SIMD2<Float>(i.uv.z, i.uv.w) : SIMD2<Float>(i.rect.z, i.rect.w)
            let tableIdx = powCache.index(for: e)
            let powTable = powCache.tables[tableIdx].1
            let means = lcd && !byChannel ? powCache.lcdMeans(at: tableIdx, exponent: e) : []
            var count: UInt64 = 0
            computeSegments(r, solid: nil, clip: clip)
            var k = 0
            for y in r.1..<r.3 {
                let py = Float(y) + 0.5
                while segs[k].y1 <= y { k += 1 }
                let seg = segs[k]
                let whole = seg.whole
                let ty = Int(i.uv.y) + Int(floorf(py - i.rect.y))
                if !lcd && !filtered {
                    if ty < 0 || ty >= ph { continue }
                    let rowStart = ty * pw
                    let t0 = Int(i.uv.x) + Int(floorf(Float(r.0) + 0.5 - i.rect.x)) - Int(r.0)
                    for runIdx in 0..<seg.vis.len {
                        let (va, vb) = seg.vis.runs[runIdx]
                        let first = t0 + Int(va)
                        let length = Int(vb - va)
                        if length >= 4, first >= 0, first <= pw - length,
                           Float(va) + 0.5 >= whole.0, Float(vb) - 0.5 <= whole.1 {
                            if depth == 0, !surface.linear {
                                let dest = surface.base + surface.at(va, y)
                                count += mask.withUnsafeBufferPointer {
                                    CpuBootBlendLanes.overMask(dest, mask: $0.baseAddress! + rowStart + first,
                                                               count: length, fill: i.fill, lut: powTable)
                                }
                                continue
                            }
                            if depth > 0 {
                                let top = layers[depth - 1]
                                let start = slot(va, y)
                                let half = scene.half
                                count += mask.withUnsafeBufferPointer { src in
                                    top.px.withUnsafeMutableBufferPointer { dst in
                                        CpuBootBlendLanes.overMaskLayer(dst.baseAddress! + start,
                                            mask: src.baseAddress! + rowStart + first, count: length,
                                            fill: i.fill, lut: powTable, additive: top.additive, half: half)
                                    }
                                }
                                continue
                            }
                        }
                        for x in va..<vb {
                            let gx = t0 + Int(x)
                            if gx < 0 || gx >= pw { continue }
                            let v = mask[rowStart + gx]
                            if v == 0 { continue }
                            count += 1
                            let px = Float(x) + 0.5
                            let a = (px >= whole.0 && px <= whole.1) ? 1.0 : clip.alpha(SIMD2<Float>(px, py))
                            let cov = powTable[Int(v)]
                            put(x, y, i.fill * (cov * a))
                        }
                    }
                    continue
                }
                for runIdx in 0..<seg.vis.len {
                    let (va, vb) = seg.vis.runs[runIdx]
                    if byChannel, !lcdVertical, !surface.linear, vb - va >= 4,
                       Float(va) + 0.5 >= whole.0, Float(vb) - 0.5 <= whole.1,
                       ty >= lcdLoY, ty <= lcdHiY {
                        let tx = lcdOriginX + 3 * Int(floorf(Float(va) + 0.5 - i.rect.x))
                        let length = Int(vb - va)
                        if tx >= lcdLoX, tx <= lcdHiX + 1 - length * 3 {
                            let dest = surface.base + surface.at(va, y)
                            count += mask.withUnsafeBufferPointer { pixels in
                                CpuBootBlendLanes.overLCD(dest, mask: pixels.baseAddress! + ty * pw + tx,
                                    count: length, fill: i.fill, lut: powTable, bgr: lcdBGR)
                            }
                            continue
                        }
                    }
                    for x in va..<vb {
                        let px = Float(x) + 0.5
                        @inline(__always)
                        func alpha() -> Float {
                            (px >= whole.0 && px <= whole.1) ? 1.0 : clip.alpha(SIMD2<Float>(px, py))
                        }
                        if lcd {
                            let ox = Int(floorf(px - i.rect.x))
                            let oy = Int(floorf(py - i.rect.y))
                            let s0: UInt8
                            let s1: UInt8
                            let s2: UInt8
                            if lcdVertical {
                                let tx = lcdOriginX + ox
                                let ty3 = lcdOriginY + oy * 3
                                s0 = loadLCD(tx, ty3)
                                s1 = loadLCD(tx, ty3 + 1)
                                s2 = loadLCD(tx, ty3 + 2)
                            } else {
                                let tx = lcdOriginX + ox * 3
                                let ty1 = lcdOriginY + oy
                                s0 = loadLCD(tx, ty1)
                                s1 = loadLCD(tx + 1, ty1)
                                s2 = loadLCD(tx + 2, ty1)
                            }
                            let c0 = lcdBGR ? s2 : s0
                            let c1 = s1
                            let c2 = lcdBGR ? s0 : s2
                            if c0 == 0 && c1 == 0 && c2 == 0 { continue }
                            count += 1
                            let a = alpha()
                            if byChannel {
                                let k0 = powTable[Int(c0)]
                                let k1 = powTable[Int(c1)]
                                let k2 = powTable[Int(c2)]
                                let meanA = (k0 + k1 + k2) * (1.0 / 3.0)
                                let f = i.fill * a
                                surface.blendLCD(
                                    x,
                                    y,
                                    SIMD4<Float>(f.x * k0, f.y * k1, f.z * k2, f.w * meanA),
                                    SIMD3<Float>(f.w * k0, f.w * k1, f.w * k2)
                                )
                            } else {
                                let meanA = means[Int(c0) + Int(c1) + Int(c2)]
                                put(x, y, i.fill * meanA * a)
                            }
                            continue
                        }
                        let cov: Float
                        if filtered {
                            let p: SIMD2<Float>
                            if rotated {
                                let d = SIMD2<Float>(px - centre.x, py - centre.y)
                                p = SIMD2<Float>(centre.x + cVal * d.x + sVal * d.y, centre.y - sVal * d.x + cVal * d.y)
                                if p.x < i.rect.x || p.y < i.rect.y || p.x >= i.rect.x + i.rect.z || p.y >= i.rect.y + i.rect.w {
                                    continue
                                }
                            } else {
                                p = SIMD2<Float>(px, py)
                            }
                            let lx = (p.x - i.rect.x) * span.x / i.rect.z - 0.5
                            let ly = (p.y - i.rect.y) * span.y / i.rect.w - 0.5
                            let bx = floorf(lx)
                            let by = floorf(ly)
                            let fx = lx - bx
                            let fy = ly - by
                            let tx = Int(i.uv.x + bx)
                            let ty2 = Int(i.uv.y + by)
                            let s00 = Float(load(tx, ty2)) / 255.0
                            let s10 = Float(load(tx + 1, ty2)) / 255.0
                            let s01 = Float(load(tx, ty2 + 1)) / 255.0
                            let s11 = Float(load(tx + 1, ty2 + 1)) / 255.0
                            let c0 = s00 * (1.0 - fx) + s10 * fx
                            let c1 = s01 * (1.0 - fx) + s11 * fx
                            let cValPix = c0 * (1.0 - fy) + c1 * fy
                            if cValPix <= 0.0 { continue }
                            cov = (e == 1.0) ? cValPix : powf(cValPix, e)
                        } else {
                            let v = load(Int(i.uv.x) + Int(floorf(px - i.rect.x)), ty)
                            if v == 0 { continue }
                            cov = powTable[Int(v)]
                        }
                        count += 1
                        let a = alpha()
                        put(x, y, i.fill * (cov * a))
                    }
                }
            }
            stats.glyphPx += count
        }

        /// Closed-form anisotropic box coverage matching Metal/GL `outline_coverage(..., halfY, halfX)`.
        @inline(__always)
        private static func outlineCoverageAnisotropic(
            store: OutlineStore,
            record: UInt32,
            hint: UInt32,
            local: SIMD2<Float>,
            scale: Float,
            radius r: Float,
            halfY hy: Float,
            halfX hx: Float
        ) -> Float {
            if hy == hx {
                return OutlineCover.coverage(store: store, record: record, hint: hint, local: local,
                                             scale: scale, radius: r, halfWidth: hy)
            }
            @inline(__always) func f(_ bits: UInt32) -> Float { Float(bitPattern: bits) }
            let head = store.texel(record)
            let count = head[1]
            guard count > 0 else { return 0 }
            let y0 = f(head[2])
            let invH = f(head[3])

            let hintData: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)? = hint != 0
                ? (
                    SIMD4<Float>(f(store.texel(hint)[0]), f(store.texel(hint)[1]), f(store.texel(hint)[2]), f(store.texel(hint)[3])),
                    SIMD4<Float>(f(store.texel(hint + 1)[0]), f(store.texel(hint + 1)[1]), f(store.texel(hint + 1)[2]), f(store.texel(hint + 1)[3])),
                    SIMD4<Float>(f(store.texel(hint + 2)[0]), f(store.texel(hint + 2)[1]), f(store.texel(hint + 2)[2]), f(store.texel(hint + 2)[3]))
                )
                : nil
            @inline(__always) func hintedY(_ y: Float) -> Float {
                guard let (a, b, c) = hintData else { return y }
                return OutlineCover.hintY(y, a, b, c)
            }
            let reach: Float = hintData != nil ? GlyphOutline.hintReach : 0

            let (b0, b1): (UInt32, UInt32)
            if count > 1 {
                let last = Float(count - 1)
                @inline(__always) func band(_ u: Float) -> UInt32 {
                    UInt32(min(max(floor((u / scale - y0) * invH), 0), last))
                }
                b0 = band(local.y - hy - 2 * r - reach)
                b1 = band(local.y + hy + reach)
            } else {
                b0 = 0
                b1 = 0
            }

            var acc: Float = 0
            for band in b0...max(b0, b1) {
                let e0: Float = count > 1 ? (y0 + Float(band) / invH) * scale : -3.0e38
                let e1: Float = count > 1 ? (y0 + Float(band + 1) / invH) * scale : 3.0e38
                let entry = store.texel(head[0] &+ band)
                let sorted = entry[1] > UInt32(OutlineBuilder.sortMin)
                for k in 0..<entry[1] {
                    let t0 = store.texel(entry[0] &+ 2 * k)
                    let t1 = store.texel(entry[0] &+ 2 * k + 1)
                    if f(t1[3]) * scale + r - local.x <= -hx {
                        if sorted { break }
                        continue
                    }
                    let code = t1[2]
                    let oa = OutlineCover.moved(code & 15, radius: r)
                    let ob = OutlineCover.moved((code >> 4) & 15, radius: r)
                    let p0 = SIMD2<Float>(f(t0[0]) * scale + oa.x, hintedY(f(t0[1]) * scale + oa.y))
                    var p1 = SIMD2<Float>(f(t0[2]) * scale + oa.x, hintedY(f(t0[3]) * scale + oa.y))
                    let p2 = SIMD2<Float>(f(t1[0]) * scale + ob.x, hintedY(f(t1[1]) * scale + ob.y))
                    var wlo = -hy
                    var whi = hy
                    let be0 = hintedY(e0 + oa.y)
                    let be1 = hintedY(e1 + oa.y)
                    if (code & OutlineBuilder.connectorBit) != 0 {
                        p1 = (p0 + p2) * 0.5
                    } else {
                        wlo = max(wlo, be0 - local.y)
                        whi = min(whi, be1 - local.y)
                    }
                    let q1 = p0 - local
                    let q2 = p1 - local
                    let q3 = p2 - local
                    let lo = max(wlo, min(q1.y, q3.y))
                    let hi = min(whi, max(q1.y, q3.y))
                    if hi <= lo || max(q1.x, q3.x) <= -hx {
                        continue
                    }
                    if min(q1.x, q3.x) >= hx {
                        let cy3 = min(max(q3.y, wlo), whi)
                        let cy1 = min(max(q1.y, wlo), whi)
                        acc += 2.0 * hx * (cy3 - cy1)
                        continue
                    }
                    let ty = OutlineCover.yLanes(q1: q1.y, q2: q2.y, q3: q3.y, lo: lo, hi: hi)
                    acc += OutlineCover.integrateX(q1: (q1.x, q1.y), q2: (q2.x, q2.y), q3: (q3.x, q3.y), t: ty, hx: hx)
                }
            }
            return min(1.0, abs(acc) / (4.0 * hx * hy))
        }

        @inline(__always)
        private static func outlineFir5(_ cm2: Float, _ cm1: Float, _ c0: Float, _ cp1: Float, _ cp2: Float, firMode: UInt32) -> Float {
            if firMode == 2 {
                return ((cm2 + cp2) + 2.0 * (cm1 + cp1) + 3.0 * c0) / 9.0
            }
            return (8.0 * (cm2 + cp2) + 77.0 * (cm1 + cp1) + 86.0 * c0) / 256.0
        }

        @inline(__always)
        private static func outline2DChannel(
            store: OutlineStore,
            record: UInt32,
            hint: UInt32,
            local: SIMD2<Float>,
            scale: Float,
            radius r: Float,
            halfWidth hw: Float,
            channel ch: SIMD4<Float>,
            strength: Float,
            parityFlip: Bool,
            parityFlipY: Bool = false,
            firMode: UInt32
        ) -> Float {
            let pxStep = 2.0 * hw
            let ox = (parityFlip && !parityFlipY) ? -(ch.x * strength) : (ch.x * strength)
            let oy = (parityFlip && parityFlipY) ? -(ch.y * strength) : (ch.y * strength)
            let sampleLocal = local + SIMD2<Float>(ox * pxStep, -oy * pxStep)
            let rx = max(ch.z, 0.05) * pxStep
            let ry = max(ch.w, 0.05) * pxStep
            if firMode == 1 {
                let inner = outlineCoverageAnisotropic(store: store, record: record, hint: hint, local: sampleLocal,
                                                       scale: scale, radius: r, halfY: ry * 0.65, halfX: rx * 0.65)
                let outer = outlineCoverageAnisotropic(store: store, record: record, hint: hint, local: sampleLocal,
                                                       scale: scale, radius: r, halfY: ry * 1.35, halfX: rx * 1.35)
                return 0.55 * inner + 0.45 * outer
            }
            if firMode == 2 {
                let inner = outlineCoverageAnisotropic(store: store, record: record, hint: hint, local: sampleLocal,
                                                       scale: scale, radius: r, halfY: ry * 0.70, halfX: rx * 0.70)
                let outer = outlineCoverageAnisotropic(store: store, record: record, hint: hint, local: sampleLocal,
                                                       scale: scale, radius: r, halfY: ry * 1.30, halfX: rx * 1.30)
                return 0.65 * inner + 0.35 * outer
            }
            return outlineCoverageAnisotropic(store: store, record: record, hint: hint, local: sampleLocal,
                                              scale: scale, radius: r, halfY: ry, halfX: rx)
        }

        private static func outlineTileCoverage(
            store: OutlineStore,
            record: UInt32,
            pixel p: SIMD2<Float>,
            geom: RenderSubpixelGeometry
        ) -> Float {
            let count = min(store.texel(record)[0], 64)
            var dest: UInt32 = 0
            let strength = min(max(geom.params.x, 0.0), 1.0)
            for idx in 0..<count {
                if dest >= 255 { break }
                let base = record &+ 1 &+ 3 &* idx
                let bounds = store.texel(base)
                let lo = SIMD2<Float>(Float(bounds[0]), Float(bounds[1]))
                let hi = lo + SIMD2<Float>(Float(bounds[2]), Float(bounds[3]))
                if p.x < lo.x || p.y < lo.y || p.x >= hi.x || p.y >= hi.y { continue }
                let placementBits = store.texel(base &+ 1)
                let px = Float(bitPattern: placementBits[0])
                let py = Float(bitPattern: placementBits[1])
                let scale = Float(bitPattern: placementBits[2])
                let radius = Float(bitPattern: placementBits[3])
                let glyph = store.texel(base &+ 2)
                let gmode = glyph[2]
                let cov: Float
                if gmode == 10 || gmode == 11 || gmode == 12 {
                    let tileCol = Int(floorf(p.x))
                    var chIdx = tileCol % 3
                    if chIdx < 0 { chIdx += 3 }
                    let logicalX = Float((tileCol - chIdx) / 3) + 0.5
                    let local2d = SIMD2<Float>(logicalX - px / 3.0, py - p.y)
                    let ch = chIdx == 0 ? geom.red : (chIdx == 1 ? geom.green : geom.blue)
                    cov = outline2DChannel(store: store, record: glyph[0], hint: glyph[1], local: local2d,
                                           scale: scale, radius: radius, halfWidth: 0.5,
                                           channel: ch, strength: strength, parityFlip: false, firMode: gmode - 10)
                } else {
                    let horiz3 = gmode == 3 || gmode == 5 || gmode == 6
                    let vert3 = gmode == 7 || gmode == 8 || gmode == 9
                    let across: Float = horiz3 ? 3.0 : 1.0
                    let down: Float = vert3 ? 3.0 : 1.0
                    let local = SIMD2<Float>((p.x - px) / across, (py - p.y) / down)
                    if gmode == 5 || gmode == 6 || gmode == 8 || gmode == 9 {
                        let vertical = gmode == 8 || gmode == 9
                        let filter: UInt32 = (gmode == 5 || gmode == 8) ? 1 : 2
                        let subStep: Float = 1.0 / 3.0
                        let sub: Float = 0.5 / 3.0
                        let axis = vertical ? SIMD2<Float>(0, -subStep) : SIMD2<Float>(subStep, 0)
                        let hy = vertical ? sub : 0.5
                        let hx = vertical ? 0.5 : sub
                        let cm2 = outlineCoverageAnisotropic(store: store, record: glyph[0], hint: glyph[1], local: local - 2.0 * axis, scale: scale, radius: radius, halfY: hy, halfX: hx)
                        let cm1 = outlineCoverageAnisotropic(store: store, record: glyph[0], hint: glyph[1], local: local - axis, scale: scale, radius: radius, halfY: hy, halfX: hx)
                        let c0  = outlineCoverageAnisotropic(store: store, record: glyph[0], hint: glyph[1], local: local, scale: scale, radius: radius, halfY: hy, halfX: hx)
                        let cp1 = outlineCoverageAnisotropic(store: store, record: glyph[0], hint: glyph[1], local: local + axis, scale: scale, radius: radius, halfY: hy, halfX: hx)
                        let cp2 = outlineCoverageAnisotropic(store: store, record: glyph[0], hint: glyph[1], local: local + 2.0 * axis, scale: scale, radius: radius, halfY: hy, halfX: hx)
                        cov = outlineFir5(cm2, cm1, c0, cp1, cp2, firMode: filter)
                    } else {
                        cov = outlineCoverageAnisotropic(store: store, record: glyph[0], hint: glyph[1], local: local, scale: scale, radius: radius, halfY: 0.5, halfX: 0.5)
                    }
                }
                let a = UInt32((min(max(cov, 0.0), 1.0) * 255.0).rounded(.toNearestOrEven))
                dest = a + (dest * (255 - a) + 127) / 255
            }
            return Float(dest) / 255.0
        }

        /// Direct Windfoil glyphs keep their outlines while a text run changes scale.
        mutating func drawOutline(_ i: RenderInstance, _ r: (UInt32, UInt32, UInt32, UInt32), _ clip: CpuBootShade.Clip) {
            guard let store = scene.outlines,
                  let record = UInt32(exactly: i.border.x), let hint = UInt32(exactly: i.border.y) else { return }
            let zoom = i.radii.w
            let halfWidth = 0.5 / zoom
            let mode = UInt32(max(0.0, floorf(i.border.w + 0.5)))
            let horiz3 = mode == 3 || mode == 5 || mode == 6
            let vert3 = mode == 7 || mode == 8 || mode == 9
            let across: Float = horiz3 ? 3.0 : 1.0
            let down: Float = vert3 ? 3.0 : 1.0
            let directBGR = mode == 4 && i.params.w >= 0
            let rgb = (mode == 2 || directBGR) && scene.lcd && depth == 0 && scene.clear.w >= 1.0
            let subpixelLayout = directBGR ? 2 : UInt32(max(0.0, floorf(i.uv.x + 0.5)))
            let firMode = UInt32(max(0.0, floorf(i.uv.y + 0.5)))
            let exponent = i.params.w
            let geom = scene.subpixelGeometry
            let strength = min(max(geom.params.x, 0.0), 1.0)
            let is2DDirect = mode == 2 && subpixelLayout == 5
            let is2DPacked = mode == 10 || mode == 11 || mode == 12
            let dstOriginX: Float = i.params.w < 0.0 ? (i.rect.x + 1.0) : i.rect.x
            let penLogicalX: Float = (i.radii.x - dstOriginX) / 3.0
            @inline(__always)
            func coverage(_ local: SIMD2<Float>, hy: Float = halfWidth, hx: Float = halfWidth) -> Float {
                Self.outlineCoverageAnisotropic(store: store, record: record, hint: hint, local: local,
                                                scale: i.radii.z, radius: i.border.z, halfY: hy, halfX: hx)
            }
            @inline(__always)
            func firSample(_ local: SIMD2<Float>, vertical: Bool, filter: UInt32) -> Float {
                let subStep = (2.0 * halfWidth) / 3.0
                let sub = halfWidth / 3.0
                let axis = vertical ? SIMD2<Float>(0, -subStep) : SIMD2<Float>(subStep, 0)
                let hy = vertical ? sub : halfWidth
                let hx = vertical ? halfWidth : sub
                let cm2 = coverage(local - 2.0 * axis, hy: hy, hx: hx)
                let cm1 = coverage(local - axis, hy: hy, hx: hx)
                let c0  = coverage(local, hy: hy, hx: hx)
                let cp1 = coverage(local + axis, hy: hy, hx: hx)
                let cp2 = coverage(local + 2.0 * axis, hy: hy, hx: hx)
                return Self.outlineFir5(cm2, cm1, c0, cp1, cp2, firMode: filter)
            }
            computeSegments(r, solid: nil, clip: clip)
            var segmentIndex = 0
            for y in r.1..<r.3 {
                let py = Float(y) + 0.5
                while segs[segmentIndex].y1 <= y { segmentIndex += 1 }
                let segment = segs[segmentIndex]
                for run in 0..<segment.vis.len {
                    let (start, end) = segment.vis.runs[run]
                    for x in start..<end {
                        let px = Float(x) + 0.5
                        let local = SIMD2((px - i.radii.x) / across / zoom, (i.radii.y - py) / down / zoom)
                        let alpha = px >= segment.whole.0 && px <= segment.whole.1 ? 1 : clip.alpha(SIMD2(px, py))
                        if is2DDirect {
                            let parityFlip = geom.params.y > 0.5 && (((Int(x) + Int(y)) & 1) != 0)
                            let parityFlipY = geom.params.z > 0.5
                            let cr = Self.outline2DChannel(store: store, record: record, hint: hint, local: local,
                                                           scale: i.radii.z, radius: i.border.z, halfWidth: halfWidth,
                                                           channel: geom.red, strength: strength, parityFlip: parityFlip,
                                                           parityFlipY: parityFlipY, firMode: firMode)
                            let cg = Self.outline2DChannel(store: store, record: record, hint: hint, local: local,
                                                           scale: i.radii.z, radius: i.border.z, halfWidth: halfWidth,
                                                           channel: geom.green, strength: strength, parityFlip: parityFlip,
                                                           parityFlipY: parityFlipY, firMode: firMode)
                            let cb = Self.outline2DChannel(store: store, record: record, hint: hint, local: local,
                                                           scale: i.radii.z, radius: i.border.z, halfWidth: halfWidth,
                                                           channel: geom.blue, strength: strength, parityFlip: parityFlip,
                                                           parityFlipY: parityFlipY, firMode: firMode)
                            if rgb {
                                let c = SIMD3<Float>(cr, cg, cb)
                                guard c.x > 0 || c.y > 0 || c.z > 0 else { continue }
                                stats.glyphPx += 1
                                let weights: SIMD3<Float> = exponent == 1.0
                                    ? c
                                    : SIMD3(c.x > 0 ? powf(c.x, exponent) : 0,
                                            c.y > 0 ? powf(c.y, exponent) : 0,
                                            c.z > 0 ? powf(c.z, exponent) : 0)
                                let meanA = (weights.x + weights.y + weights.z) * (1.0 / 3.0)
                                let fill = i.fill * alpha
                                surface.blendLCD(x, y, fill * SIMD4(weights, meanA), weights * fill.w)
                            } else {
                                let value = (cr + cg + cb) * (1.0 / 3.0)
                                guard value > 0 else { continue }
                                stats.glyphPx += 1
                                let cov = exponent == 1.0 ? value : powf(value, exponent)
                                put(x, y, i.fill * cov * alpha)
                            }
                        } else if rgb {
                            let vertical = subpixelLayout == 3 || subpixelLayout == 4
                            let bgr = subpixelLayout == 2 || subpixelLayout == 4
                            let subStep = (2.0 * halfWidth) / 3.0
                            let axis = vertical ? SIMD2<Float>(0, -subStep) : SIMD2<Float>(subStep, 0)
                            let spatial: SIMD3<Float>
                            if firMode == 1 || firMode == 2 {
                                let sub = halfWidth / 3.0
                                let hy = vertical ? sub : halfWidth
                                let hx = vertical ? halfWidth : sub
                                let s0 = coverage(local - 3.0 * axis, hy: hy, hx: hx)
                                let s1 = coverage(local - 2.0 * axis, hy: hy, hx: hx)
                                let s2 = coverage(local - axis, hy: hy, hx: hx)
                                let s3 = coverage(local, hy: hy, hx: hx)
                                let s4 = coverage(local + axis, hy: hy, hx: hx)
                                let s5 = coverage(local + 2.0 * axis, hy: hy, hx: hx)
                                let s6 = coverage(local + 3.0 * axis, hy: hy, hx: hx)
                                spatial = SIMD3(
                                    Self.outlineFir5(s0, s1, s2, s3, s4, firMode: firMode),
                                    Self.outlineFir5(s1, s2, s3, s4, s5, firMode: firMode),
                                    Self.outlineFir5(s2, s3, s4, s5, s6, firMode: firMode)
                                )
                            } else {
                                spatial = SIMD3(
                                    coverage(local - axis),
                                    coverage(local),
                                    coverage(local + axis)
                                )
                            }
                            let c = bgr ? SIMD3(spatial.z, spatial.y, spatial.x) : spatial
                            guard c.x > 0 || c.y > 0 || c.z > 0 else { continue }
                            stats.glyphPx += 1
                            let weights: SIMD3<Float> = exponent == 1.0
                                ? c
                                : SIMD3(c.x > 0 ? powf(c.x, exponent) : 0,
                                        c.y > 0 ? powf(c.y, exponent) : 0,
                                        c.z > 0 ? powf(c.z, exponent) : 0)
                            let meanA = (weights.x + weights.y + weights.z) * (1.0 / 3.0)
                            let fill = i.fill * alpha
                            surface.blendLCD(x, y, fill * SIMD4(weights, meanA), weights * fill.w)
                        } else {
                            let value: Float
                            if mode == 4 && !directBGR {
                                value = Self.outlineTileCoverage(store: store, record: record,
                                                                 pixel: SIMD2(px - i.radii.x, py - i.radii.y), geom: geom)
                            } else if is2DPacked {
                                let tileCol = Int(floorf(px - dstOriginX))
                                var chIdx = tileCol % 3
                                if chIdx < 0 { chIdx += 3 }
                                let logicalX = Float((tileCol - chIdx) / 3) + 0.5
                                let local2d = SIMD2<Float>((logicalX - penLogicalX) / zoom, (i.radii.y - py) / zoom)
                                let ch = chIdx == 0 ? geom.red : (chIdx == 1 ? geom.green : geom.blue)
                                value = Self.outline2DChannel(store: store, record: record, hint: hint, local: local2d,
                                                              scale: i.radii.z, radius: i.border.z, halfWidth: halfWidth,
                                                              channel: ch, strength: strength, parityFlip: false, firMode: mode - 10)
                            } else if mode == 5 || mode == 6 {
                                value = firSample(local, vertical: false, filter: mode == 5 ? 1 : 2)
                            } else if mode == 8 || mode == 9 {
                                value = firSample(local, vertical: true, filter: mode == 8 ? 1 : 2)
                            } else {
                                value = coverage(local)
                            }
                            guard value > 0 else { continue }
                            stats.glyphPx += 1
                            let cov: Float
                            if exponent < 0.0 {
                                cov = (min(max(value, 0.0), 1.0) * 255.0).rounded(.toNearestOrEven) / 255.0
                            } else {
                                cov = exponent == 1.0 ? value : powf(value, exponent)
                            }
                            put(x, y, i.fill * cov * alpha)
                        }
                    }
                }
            }
        }

        mutating func drawBackdrop(_ i: RenderInstance, r: (UInt32, UInt32, UInt32, UInt32), clip: CpuBootShade.Clip) {
            guard let at = bins.blurs.firstIndex(where: { $0.0 == currentN }),
                  let b = blurred[at] else {
                return
            }
            let filter = scene.backdropFilter(at: currentN)
            for y in r.1..<r.3 {
                for x in r.0..<r.2 {
                    let p = SIMD2<Float>(Float(x) + 0.5, Float(y) + 0.5)
                    let (color, coverage) = CpuBootBackdrop.sample(b, inst: i, clip: clip, p: p, matrix: filter,
                                                                 srgbBlend: scene.srgbBlend)
                    guard coverage > 0 else { continue }
                    if depth == 0 {
                        surface.replace(x, y, color: color, coverage: coverage)
                    } else {
                        let layer = layers[depth - 1]
                        let index = slot(x, y)
                        let src = f16x4(color * coverage, scene.half)
                        layer.px[index] = f16x4(src + layer.px[index] * (1 - coverage), scene.half)
                    }
                }
            }
        }

        /// Draw the leaf directly into its parent, using the intersection of
        /// both clips and the product of all hole masks for source coverage.
        mutating func drawInlineCutout(_ draw: InlineCutoutDraw, _ r: (UInt32, UInt32, UInt32, UInt32)) {
            let begin = scene.instances[Int(draw.layerInstance)]
            let leaf = scene.instances[Int(draw.leafInstance)]
            let outer = CpuBootShade.Clip.ofStops(begin, scene.fadeStops)
            let leafClip = leaf.clip == NO_CLIP && leaf.fade == .zero
                ? nil : CpuBootShade.Clip.ofStops(leaf, scene.fadeStops)
            let page = Int(draw.imagePage)
            guard !draw.leafIsImage || scene.images.indices.contains(page) else { return }
            computeSegments(r, solid: nil, clip: outer)
            var k = 0
            for y in r.1..<r.3 {
                let py = Float(y) + 0.5
                while segs[k].y1 <= y { k += 1 }
                let seg = segs[k]
                for runIdx in 0..<seg.vis.len {
                    let (va, vb) = seg.vis.runs[runIdx]
                    for x in va..<vb {
                        let p = SIMD2<Float>(Float(x) + 0.5, py)
                        var coverage: Float = 1
                        for n in 0..<Int(draw.holeCount) { coverage *= holeAlpha(p, draw.holes[n]) }
                        if coverage <= 0 { continue }
                        let c = draw.leafIsImage
                            ? CpuBootShade.image(leaf, page: scene.images[page], p: p, srgbBlend: scene.srgbBlend)
                            : CpuBootShade.boxes(leaf, kind: 0, p: p)
                        if c == .zero { continue }
                        let oa = p.x >= seg.whole.0 && p.x <= seg.whole.1 ? 1 : outer.alpha(p)
                        let a = oa * (leafClip?.alpha(p) ?? 1) * coverage
                        stats.shadedPx += 1
                        if a > 0 { put(x, y, c * a) }
                    }
                }
            }
        }

        mutating func drawImage(_ i: RenderInstance, _ r: (UInt32, UInt32, UInt32, UInt32), _ clip: CpuBootShade.Clip) {
            guard i.params.x >= 0, i.params.x < Float(scene.images.count),
                  let prepared = CpuBootPreparedImage(i, page: scene.images[Int(i.params.x)],
                                                      srgbBlend: scene.srgbBlend) else { return }
            computeSegments(r, solid: prepared.interior, clip: clip)
            let direct = depth == 0 && !surface.linear ? prepared.directOffset : nil
            var k = 0
            for y in r.1..<r.3 {
                while segs[k].y1 <= y { k += 1 }
                let seg = segs[k]
                guard let row = prepared.prepareRow(y) else { continue }
                for runIdx in 0..<seg.vis.len {
                    let (va, vb) = seg.vis.runs[runIdx]
                    let start = min(vb, max(va, seg.solid.0))
                    let end = max(start, min(vb, seg.solid.1))
                    drawImageEdge(prepared, row, y, va..<start, seg.whole, clip)
                    if start < end {
                        if let direct {
                            let offset = surface.at(start, y)
                            precondition(offset + Int(end - start) * 4 <= surface.len)
                            let counts = prepared.blit(start, end, y: y, offset: direct, into: surface.base + offset)
                            stats.spanPx += counts.opaque
                            stats.shadedPx += counts.shaded
                        } else {
                            for x in start..<end {
                                let c = prepared.sample(row, at: Float(x) + 0.5, interior: true)
                                if c == .zero { continue }
                                stats.shadedPx += 1
                                put(x, y, c)
                            }
                        }
                    }
                    drawImageEdge(prepared, row, y, end..<vb, seg.whole, clip)
                }
            }
        }

        @inline(__always)
        mutating func drawImageEdge(_ prepared: CpuBootPreparedImage, _ row: CpuBootPreparedImage.Row,
                                    _ y: UInt32, _ range: Range<UInt32>, _ whole: (Float, Float),
                                    _ clip: CpuBootShade.Clip) {
            for x in range {
                let px = Float(x) + 0.5
                let c = prepared.sample(row, at: px, interior: false)
                if c == .zero { continue }
                let alpha = px >= whole.0 && px <= whole.1 ? 1 : clip.alpha(SIMD2(px, row.y))
                stats.shadedPx += 1
                put(x, y, c * alpha)
            }
        }
    }

    public static func run(
        scene: CpuBootScene,
        bins: CpuBootBin.Bins,
        target: inout CpuBootTarget,
        tiles: [UInt32],
        exec: any CpuBootExec,
        wide: any CpuBootExec
    ) -> CpuBootReport {
        run(scene: scene, bins: bins, target: &target, tiles: tiles, exec: exec, wide: wide, cached: [:])
    }

    static func run(
        scene: CpuBootScene, bins: CpuBootBin.Bins, target: inout CpuBootTarget, tiles: [UInt32],
        exec: any CpuBootExec, wide: any CpuBootExec, cached: [CpuLayerRef: CpuLayerBitmap]
    ) -> CpuBootReport {
        var report = CpuBootReport()
        report.threads = exec.threads
        report.countLayers(bins)
        if tiles.isEmpty { return report }

        let linearTarget = !scene.srgbBlend
        let clearBGRA: (UInt8, UInt8, UInt8, UInt8)
        if linearTarget {
            clearBGRA = CpuBootBlend.quantizeLinearColor(scene.clear)
        } else {
            let clearScaled = SIMD4<Float>(
                min(max(scene.clear.x, 0.0), 1.0) * 255.0,
                min(max(scene.clear.y, 0.0), 1.0) * 255.0,
                min(max(scene.clear.z, 0.0), 1.0) * 255.0,
                min(max(scene.clear.w, 0.0), 1.0) * 255.0
            )
            clearBGRA = (
                CpuBootBlend.quantize(clearScaled.z),
                CpuBootBlend.quantize(clearScaled.y),
                CpuBootBlend.quantize(clearScaled.x),
                CpuBootBlend.quantize(clearScaled.w)
            )
        }

        /// Prerenders upright buffers for all 90°-turned layers visible in `tiles` (`raster/turn.rs::prerender`, `#2213`).
        var turnedBuffers: [TurnedBuffer?] = []
        for (p, l) in bins.layers.enumerated() {
            guard let turn = l.turn, l.show == .render else { continue }
            // Nested turned layers prerender inside their enclosing turned layer's sub-scene.
            if bins.layers.contains(where: { ($0.turn != nil || $0.cacheRef != nil) && $0.begin < l.begin && l.end < $0.end }) { continue }
            let b = bins.bounds[Int(l.end)]
            let shown = tiles.contains { t in
                let tx = t % bins.cols
                let ty = t / bins.cols
                return Int32(tx * CpuBootBin.tileW) < b.z
                    && Int32((tx + 1) * CpuBootBin.tileW) > b.x
                    && Int32(ty * CpuBootBin.tileH) < b.w
                    && Int32((ty + 1) * CpuBootBin.tileH) > b.y
            }
            guard shown else { continue }
            let t = turn.target
            let w = Int(t.z - t.x)
            let h = Int(t.w - t.y)
            guard w > 0, h > 0 else { continue }
            let dx = -Float(t.x)
            let dy = -Float(t.y)
            var moved: [RenderInstance] = []
            let startIdx = Int(l.begin) + 1
            let endIdx = Int(l.end)
            if startIdx < endIdx && endIdx <= scene.instances.count {
                moved.reserveCapacity(endIdx - startIdx)
                for idx in startIdx..<endIdx {
                    var copy = scene.instances[idx]
                    copy.translate(dx: dx, dy: dy)
                    moved.append(copy)
                }
            }
            let part = scene.part(instances: moved, size: (w, h), indexOffset: UInt32(startIdx))
            let partBins = CpuBootBin.Bins.build(for: part)
            var partTarget = CpuBootTarget(width: w, height: h)
            let allTiles = (0..<partBins.tileCount).map(UInt32.init)
            _ = run(scene: part, bins: partBins, target: &partTarget, tiles: allTiles, exec: exec, wide: wide)
            if turnedBuffers.isEmpty {
                turnedBuffers = Array(repeating: nil, count: bins.layers.count)
            }
            turnedBuffers[p] = TurnedBuffer(target: t, pixels: partTarget.pixels)
        }
        let doneTurned = turnedBuffers

        var blurred: [CpuBootBackdrop.Blurred?] = []
        blurred.reserveCapacity(bins.blurs.count)
        var cuts: [UInt32] = bins.blurs.map { $0.0 }
        cuts.append(UInt32.max)

        final class PhaseAccumulator: @unchecked Sendable {
            let lock = NSLock()
            var nextIndex: Int = 0
            var aggregate = CpuBootReport()
        }

        let targetStride = target.stride
        let targetLen = target.pixels.count
        var from: UInt32 = 0

        for (phase, until) in cuts.enumerated() {
            let phaseFrom = from
            let doneBlurred = blurred
            let acc = PhaseAccumulator()
            target.pixels.withUnsafeMutableBufferPointer { pxBuf in
                let rawPtr = pxBuf.baseAddress!
                let surface = Surface(base: rawPtr, len: targetLen, stride: targetStride, linear: linearTarget)
                let chunk = tiles.count > 512 ? 16 : 1
                exec.runWithScratch { pool, slot in
                    var painter = TilePainter(scene: scene, bins: bins, surface: surface, blurred: doneBlurred, turned: doneTurned, cached: cached)
                    var scratch = pool?.take(slot) ?? WorkerScratch()
                    painter.exchange(&scratch)
                    defer {
                        if let pool {
                            painter.exchange(&scratch)
                            pool.store(slot, scratch)
                        }
                    }
                    while true {
                        acc.lock.lock()
                        let at = acc.nextIndex
                        acc.nextIndex += chunk
                        acc.lock.unlock()
                        if at >= tiles.count { break }
                        let endAt = min(at + chunk, tiles.count)
                        for tileIdx in at..<endAt {
                            let t = Int(tiles[tileIdx])
                            let began = RuneExecutionContext.uptimeNanoseconds
                            painter.tile = painter.tileRect(tx: UInt32(t) % bins.cols, ty: UInt32(t) / bins.cols)
                            if phase == 0 && !bins.covered[t] {
                                painter.surface.fill(painter.tile, clearBGRA)
                                painter.stats.cleared += 1
                            }
                            let list = bins.tile(t)
                            let startPos = list.firstIndex(where: { $0 >= phaseFrom }) ?? list.endIndex
                            let endPos = list.firstIndex(where: { $0 >= until }) ?? list.endIndex
                            let sub = list[startPos..<endPos]
                            painter.collectOccluders(sub)
                            for n in sub {
                                let b = bins.bounds[Int(n)]
                                let rx0 = max(UInt32(max(0, b.x)), painter.tile.0)
                                let ry0 = max(UInt32(max(0, b.y)), painter.tile.1)
                                let rx1 = min(UInt32(max(0, b.z)), painter.tile.2)
                                let ry1 = min(UInt32(max(0, b.w)), painter.tile.3)
                                if rx1 > rx0 && ry1 > ry0 {
                                    painter.draw(n, (rx0, ry0, rx1, ry1))
                                }
                            }
                            painter.depth = 0
                            let elapsed = RuneExecutionContext.uptimeNanoseconds &- began
                            painter.stats.slowestTileNs = max(painter.stats.slowestTileNs, elapsed)
                        }
                    }
                    acc.lock.lock()
                    acc.aggregate.spanPx += painter.stats.spanPx
                    acc.aggregate.shadedPx += painter.stats.shadedPx
                    acc.aggregate.glyphPx += painter.stats.glyphPx
                    acc.aggregate.cleared += painter.stats.cleared
                    acc.aggregate.slowestTileNs = max(acc.aggregate.slowestTileNs, painter.stats.slowestTileNs)
                    acc.lock.unlock()
                }
            }

            report.spanPx += acc.aggregate.spanPx
            report.shadedPx += acc.aggregate.shadedPx
            report.glyphPx += acc.aggregate.glyphPx
            report.cleared += acc.aggregate.cleared
            report.slowestTileNs = max(report.slowestTileNs, acc.aggregate.slowestTileNs)

            if phase < bins.blurs.count {
                let (n, rec) = bins.blurs[phase]
                let b = bins.bounds[Int(n)]
                let shown = tiles.contains { t in
                    let tx = t % bins.cols
                    let ty = t / bins.cols
                    return Int32(tx * CpuBootBin.tileW) < b.z
                        && Int32((tx + 1) * CpuBootBin.tileW) > b.x
                        && Int32(ty * CpuBootBin.tileH) < b.w
                        && Int32((ty + 1) * CpuBootBin.tileH) > b.y
                }
                let began = RuneExecutionContext.uptimeNanoseconds
                if shown {
                    let snapshot = target.pixels
                    let blurredResult = CpuBootBackdrop.blur(
                        record: rec,
                        viewport: (UInt32(scene.size.0), UInt32(scene.size.1)),
                        half: scene.half,
                        exec: wide
                    ) { x, y in
                        let at = Int(y) * targetStride + Int(x) * 4
                        if linearTarget {
                            return SIMD4<Float>(
                                CpuBootBlend.srgbToLinear(snapshot[at + 2]),
                                CpuBootBlend.srgbToLinear(snapshot[at + 1]),
                                CpuBootBlend.srgbToLinear(snapshot[at]),
                                Float(snapshot[at + 3]) / 255.0
                            )
                        }
                        return SIMD4<Float>(
                            Float(snapshot[at + 2]) / 255.0,
                            Float(snapshot[at + 1]) / 255.0,
                            Float(snapshot[at]) / 255.0,
                            Float(snapshot[at + 3]) / 255.0
                        )
                    }
                    blurred.append(blurredResult)
                } else {
                    blurred.append(nil)
                }
                report.blurNs += RuneExecutionContext.uptimeNanoseconds &- began
            }
            from = until
        }

        return report
    }
}
