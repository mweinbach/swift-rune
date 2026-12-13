import Foundation
#if canImport(simd)
import simd
#endif

/// `KIND_BACKDROP_BLUR` on the CPU (`cpu_boot/backdrop.rs`): dual-filter Kawase pyramid + rounded-rect composite.
public enum BackdropPyramid {
    package static let maxRecords = 4
    public static let mips: Int = 7
    public static let step: UInt32 = 1 << (mips - 1)
    public static let sigmas: [Float] = [1.58, 4.53, 9.62, 19.51, 39.15, 78.36, 156.2]

    public struct Record: Sendable {
        public let n: Int
        public let share: Float
        public let region: SIMD4<Float>
        public let origin: SIMD2<Float>
        public let size: (UInt32, UInt32)
    }

    public final class Blurred: @unchecked Sendable {
        fileprivate let up: Level
        let place: SIMD4<Float>

        package func sample(at p: SIMD2<Float>) -> SIMD4<Float> {
            up.sample(SIMD2((p.x - place.x) / place.z, (p.y - place.y) / place.w))
        }

        fileprivate init(up: Level, place: SIMD4<Float>) {
            self.up = up
            self.place = place
        }
    }

    /// A painter can keep its working buffers between frames. Returned samples
    /// keep their level checked out until the last reader has finished.
    package final class Scratch: Sendable {
        fileprivate let pixels = Pool<SIMD4<Float>>(limit: mips + 2 + maxRecords)
        fileprivate let window = Pool<SIMD4<Float>>(limit: 1)
        fileprivate let axes = Pool<Axis>(limit: 4)
        package init() {}

        package struct Stats: Sendable {
            package fileprivate(set) var retainedBytes = 0
            package fileprivate(set) var largestBuffer = 0
            package fileprivate(set) var reuses = 0
            package fileprivate(set) var allocations = 0
        }

        package var stats: Stats {
            var result = Stats()
            pixels.account(into: &result)
            window.account(into: &result)
            axes.account(into: &result)
            return result
        }

        package func trimUnused() {
            pixels.trim()
            window.trim()
            axes.trim()
        }

        package func releaseAll() {
            pixels.release()
            window.release()
            axes.release()
        }
    }

    /// The 4 MiB limit is per buffer. In particular a full-screen capture
    /// should not displace every small buffer a modal panel still needs.
    fileprivate final class Pool<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private let limit: Int
        private var generation: UInt64 = 0
        private var free: [(values: [T], peak: Int)] = []
        private var hits = 0
        private var misses = 0

        init(limit: Int) { self.limit = limit }

        func take(count: Int) -> ([T], Int, UInt64) {
            lock.lock()
            defer { lock.unlock() }
            var best: Int?
            for i in free.indices where free[i].values.capacity >= count {
                if let previous = best, free[i].values.capacity >= free[previous].values.capacity { continue }
                best = i
            }
            if let best {
                hits &+= 1
                let entry = free.remove(at: best)
                return (entry.values, max(entry.peak, count), generation)
            }
            misses &+= 1
            return ([], count, generation)
        }

        func put(_ values: [T], peak: Int, generation: UInt64) {
            guard values.capacity <= 4 * 1024 * 1024 / MemoryLayout<T>.stride else { return }
            lock.lock()
            defer { lock.unlock() }
            guard self.generation == generation else { return }
            if free.count >= limit {
                guard let i = free.indices.min(by: { free[$0].values.capacity < free[$1].values.capacity }),
                      values.capacity > free[i].values.capacity else { return }
                free.remove(at: i)
            }
            free.append((values, peak))
        }

        func account(into stats: inout Scratch.Stats) {
            lock.lock()
            defer { lock.unlock() }
            stats.allocations &+= misses
            stats.reuses &+= hits
            for entry in free {
                let bytes = entry.values.capacity * MemoryLayout<T>.stride
                stats.retainedBytes += bytes
                stats.largestBuffer = max(stats.largestBuffer, bytes)
            }
        }

        func trim() {
            lock.lock()
            defer { lock.unlock() }
            free.removeAll { $0.peak == 0 }
            for i in free.indices {
                let peak = free[i].peak
                if free[i].values.capacity > 2 * peak {
                    free[i].values = []
                    free[i].values.reserveCapacity(peak)
                }
                free[i].peak = 0
            }
        }

        func release() {
            lock.lock()
            defer { lock.unlock() }
            // A retained Blurred must not refill the pool on its way out.
            generation &+= 1
            free = []
        }
    }

    /// Writes finish before sharing the buffer with readers. Row workers may
    /// then write disjoint slices of one output level until their join.
    fileprivate class Buffer<T: Sendable>: @unchecked Sendable {
        private let pool: Pool<T>?
        private let generation: UInt64
        private let peak: Int
        var values: [T]

        init(pool: Pool<T>?, count: Int) {
            self.pool = pool
            (values, peak, generation) = pool?.take(count: count) ?? ([], count, 0)
            values.reserveCapacity(count)
        }

        deinit {
            guard let pool else { return }
            values.removeAll(keepingCapacity: true)
            pool.put(values, peak: peak, generation: generation)
        }
    }

    private static func axes(_ range: Range<UInt32>, taps: Int, scratch: Scratch?,
                             _ make: (UInt32, Int) -> Axis) -> Buffer<Axis> {
        let buffer = Buffer(pool: scratch?.axes, count: range.count * taps)
        for index in range {
            for tap in 0..<taps { buffer.values.append(make(index, tap)) }
        }
        return buffer
    }

    fileprivate final class Level: Buffer<SIMD4<Float>>, @unchecked Sendable {
        let w: UInt32
        let h: UInt32

        init(w: UInt32, h: UInt32, scratch: Scratch?) {
            self.w = w
            self.h = h
            let count = Int(w) * Int(h)
            super.init(pool: scratch?.pixels, count: count)
            values.append(contentsOf: repeatElement(.zero, count: count))
        }

        func sample(_ uv: SIMD2<Float>) -> SIMD4<Float> {
            bilinear(uv, w: w, h: h) { x, y in
                values[Int(y * w + x)]
            }
        }
    }

    package static func half(_ v: Float, nearestEven: Bool) -> Float {
        let b = v.bitPattern
        if fabsf(v) >= 6.103_515_6e-5 {
            let up: UInt32 = nearestEven ? 0x0fff + ((b >> 13) & 1) : 0
            return Float(bitPattern: (b &+ up) & 0xffff_e000)
        }
        let m: Float = 16_777_216.0
        return nearestEven ? ((v * m + 12_582_912.0) - 12_582_912.0) / m : truncf(v * m) / m
    }

    @inline(__always)
    package static func half4(_ v: SIMD4<Float>, nearestEven: Bool) -> SIMD4<Float> {
        SIMD4<Float>(half(v.x, nearestEven: nearestEven), half(v.y, nearestEven: nearestEven), half(v.z, nearestEven: nearestEven), half(v.w, nearestEven: nearestEven))
    }

    fileprivate struct Axis: Sendable {
        let i0: UInt32
        let i1: UInt32
        let f: Float
    }

    private static func levels(_ sigma: Float, top: Int) -> (Int, Float) {
        let clampedTop = max(1, min(top, sigmas.count - 1))
        let clampedSigma = min(max(sigma, sigmas[0]), sigmas[clampedTop])
        var n = clampedTop
        for candidate in 1...clampedTop where clampedSigma <= sigmas[candidate] {
            n = candidate
            break
        }
        let a = sigmas[n - 1]
        let b = sigmas[n]
        let share = min(max((clampedSigma * clampedSigma - a * a) / (b * b - a * a), 0.0), 1.0)
        return (n, share)
    }

    package static func plan(rect: SIMD4<Float>, sigma: Float, viewport: (UInt32, UInt32)) -> Record? {
        let (n, share) = levels(sigma, top: mips - 1)
        let reach = min(sigma, sigmas[n]) * 3.0 + 2.0
        let vw = Float(viewport.0)
        let vh = Float(viewport.1)
        let region = SIMD4<Float>(
            max(rect.x - reach, 0.0),
            max(rect.y - reach, 0.0),
            min(rect.x + rect.z + reach, vw),
            min(rect.y + rect.w + reach, vh)
        )
        if region.z <= region.x || region.w <= region.y { return nil }
        let align = Float(UInt32(2) << UInt32(n))
        let origin = SIMD2<Float>(floorf(region.x / align) * align, floorf(region.y / align) * align)
        func alignedHalf(_ extent: Float) -> UInt32 {
            let raw = UInt32(max(0, Int32(ceilf(extent / 2.0))))
            let rem = raw % step
            let rounded = rem == 0 ? raw : raw + (step - rem)
            return max(rounded, step)
        }
        let size = (alignedHalf(region.z - origin.x), alignedHalf(region.w - origin.y))
        return Record(n: n, share: share, region: region, origin: origin, size: size)
    }

    @inline(__always)
    private static func makeAxis(_ u: Float, _ n: UInt32) -> Axis {
        let x = u * Float(n) - 0.5
        let x0 = floorf(x)
        let maxIdx = Int32(n) - 1
        let i0 = UInt32(min(max(Int32(x0), 0), maxIdx))
        let i1 = UInt32(min(max(Int32(x0 + 1.0), 0), maxIdx))
        return Axis(i0: i0, i1: i1, f: x - x0)
    }

    @inline(__always)
    private static func mix4(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ t: Float) -> SIMD4<Float> {
        a * (1.0 - t) + b * t
    }

    @inline(__always)
    private static func tap(_ x: Axis, _ y: Axis, _ texel: (UInt32, UInt32) -> SIMD4<Float>) -> SIMD4<Float> {
        let top = mix4(texel(x.i0, y.i0), texel(x.i1, y.i0), x.f)
        let bot = mix4(texel(x.i0, y.i1), texel(x.i1, y.i1), x.f)
        return mix4(top, bot, y.f)
    }

    @inline(__always)
    private static func bilinear(_ uv: SIMD2<Float>, w: UInt32, h: UInt32, _ texel: (UInt32, UInt32) -> SIMD4<Float>) -> SIMD4<Float> {
        let x = uv.x * Float(w) - 0.5
        let y = uv.y * Float(h) - 0.5
        let fx0 = floorf(x)
        let fy0 = floorf(y)
        let fx = x - fx0
        let fy = y - fy0
        let maxX = Int32(w) - 1
        let maxY = Int32(h) - 1
        let x0 = UInt32(min(max(Int32(fx0), 0), maxX))
        let x1 = UInt32(min(max(Int32(fx0 + 1.0), 0), maxX))
        let y0 = UInt32(min(max(Int32(fy0), 0), maxY))
        let y1 = UInt32(min(max(Int32(fy0 + 1.0), 0), maxY))
        return mix4(
            mix4(texel(x0, y0), texel(x1, y0), fx),
            mix4(texel(x0, y1), texel(x1, y1), fx),
            fy
        )
    }

    @inline(__always)
    private static func down13(_ s: (Float, Float) -> SIMD4<Float>) -> SIMD4<Float> {
        let a = s(-2.0, -2.0)
        let b = s(0.0, -2.0)
        let c = s(2.0, -2.0)
        let d = s(-1.0, -1.0)
        let e = s(1.0, -1.0)
        let f = s(-2.0, 0.0)
        let g = s(0.0, 0.0)
        let h = s(2.0, 0.0)
        let i = s(-1.0, 1.0)
        let j = s(1.0, 1.0)
        let k = s(-2.0, 2.0)
        let l = s(0.0, 2.0)
        let m = s(2.0, 2.0)
        return (d + e + i + j) * 0.125
            + (a + b + g + f) * 0.03125
            + (b + c + h + g) * 0.03125
            + (f + g + l + k) * 0.03125
            + (g + h + m + l) * 0.03125
    }

    private static func runRows(
        run: ((_ job: @Sendable () -> Void) -> Void),
        threads: Int?,
        out: Level,
        y0: UInt32,
        y1: UInt32,
        row: @escaping @Sendable (UInt32, UnsafeMutableBufferPointer<SIMD4<Float>>) -> Void
    ) {
        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var next: UInt32
            let limit: UInt32
            let band: UInt32
            init(start: UInt32, limit: UInt32, threads: Int?) {
                let workers = min(Int(UInt32.max), max(1, threads ?? Int(limit)))
                self.band = max(1, (limit - start) / UInt32(workers) / 4)
                self.next = start
                self.limit = limit
            }
            func take() -> Range<UInt32>? {
                lock.lock()
                defer { lock.unlock() }
                if next >= limit { return nil }
                let y = next
                next += min(limit - next, band)
                return y..<next
            }
        }
        guard y1 > y0, out.w > 0 else { return }
        let counter = Counter(start: y0, limit: y1, threads: threads)
        let width = Int(out.w)
        out.values.withUnsafeMutableBufferPointer { buf in
            let rawBase = UInt(bitPattern: buf.baseAddress)
            let count = buf.count
            let paint: @Sendable () -> Void = {
                let ptr = UnsafeMutablePointer<SIMD4<Float>>(bitPattern: rawBase)
                while let band = counter.take(), let ptr {
                    for y in band {
                        let rowStart = Int(y) * width
                        precondition(rowStart + width <= count)
                        row(y, .init(start: ptr.advanced(by: rowStart), count: width))
                    }
                }
            }
            if threads == 1 || y1 - y0 == 1 { paint() }
            else { run(paint) }
        }
    }

    package static func blur(
        record rec: Record,
        viewport: (UInt32, UInt32),
        nearestEven: Bool,
        run: ((_ job: @Sendable () -> Void) -> Void),
        window: @escaping @Sendable (UInt32, UInt32) -> SIMD4<Float>
    ) -> Blurred {
        blur(record: rec, viewport: viewport, nearestEven: nearestEven, scratch: nil,
             run: run, window: window)
    }

    package static func blur(
        record rec: Record,
        viewport: (UInt32, UInt32),
        nearestEven: Bool,
        scratch: Scratch?,
        threads: Int? = nil,
        run: ((_ job: @Sendable () -> Void) -> Void),
        window: @escaping @Sendable (UInt32, UInt32) -> SIMD4<Float>
    ) -> Blurred {
        let pw = rec.size.0
        let ph = rec.size.1
        let extent = SIMD2<Float>(Float(pw) * 2.0, Float(ph) * 2.0)
        let vw = Float(viewport.0)
        let vh = Float(viewport.1)
        let inside = SIMD4<Float>(
            (rec.region.x - rec.origin.x) / extent.x,
            (rec.region.y - rec.origin.y) / extent.y,
            (rec.region.z - rec.origin.x) / extent.x,
            (rec.region.w - rec.origin.y) / extent.y
        )
        func dims(_ m: Int) -> (UInt32, UInt32) {
            (max(pw >> UInt32(m), 1), max(ph >> UInt32(m), 1))
        }
        func scissor(_ m: Int) -> (UInt32, UInt32, UInt32, UInt32) {
            let k = Float(UInt32(2) << UInt32(m))
            let (w, h) = dims(m)
            let sx = min(UInt32(max(0, Int32(floorf((rec.region.x - rec.origin.x) / k)) - 2)), w - 1)
            let sy = min(UInt32(max(0, Int32(floorf((rec.region.y - rec.origin.y) / k)) - 2)), h - 1)
            let sr = min(UInt32(max(0, Int32(ceilf((rec.region.z - rec.origin.x) / k)) + 2)), w)
            let sb = min(UInt32(max(0, Int32(ceilf((rec.region.w - rec.origin.y) / k)) + 2)), h)
            return (sx, sy, max(sr, sx + 1), max(sb, sy + 1))
        }

        let windowRegion = SIMD4<Float>(rec.region.x / vw, rec.region.y / vh, rec.region.z / vw, rec.region.w / vh)
        let windowMap = SIMD4<Float>(extent.x / vw, extent.y / vh, rec.origin.x / vw, rec.origin.y / vh)

        let cx0 = UInt32(max(0, Int32(floorf(rec.region.x)) - 1))
        let cy0 = UInt32(max(0, Int32(floorf(rec.region.y)) - 1))
        let cx1 = min(UInt32(max(0, Int32(ceilf(rec.region.z)) + 1)), viewport.0)
        let cy1 = min(UInt32(max(0, Int32(ceilf(rec.region.w)) + 1)), viewport.1)
        let cw = cx1 - cx0
        let cache = Buffer(pool: scratch?.window, count: Int(cy1 - cy0) * Int(cw))
        for y in cy0..<cy1 {
            for x in cx0..<cx1 {
                cache.values.append(window(x, y))
            }
        }
        let cachedWindow: @Sendable (UInt32, UInt32) -> SIMD4<Float> = { x, y in
            if x >= cx0 && x < cx1 && y >= cy0 && y < cy1 {
                return cache.values[Int((y - cy0) * cw + (x - cx0))]
            }
            return window(x, y)
        }

        var down: [Level] = []
        down.reserveCapacity(rec.n + 1)

        for m in 0...rec.n {
            let (w, h) = dims(m)
            let out = Level(w: w, h: h, scratch: scratch)
            let (sx0, sy0, sx1, sy1) = scissor(m)
            if m == 0 {
                let txStep = 1.0 / vw
                let tyStep = 1.0 / vh
                let xs = axes((sx0..<sx1), taps: 5, scratch: scratch) { tx, tap in
                    let u = (Float(tx) + 0.5) / Float(w)
                    let c = min(max(u * windowMap.x + windowMap.z + txStep * Float(tap - 2), windowRegion.x), windowRegion.z)
                    return makeAxis(c, viewport.0)
                }
                let ys = axes((sy0..<sy1), taps: 5, scratch: scratch) { ty, tap in
                    let u = (Float(ty) + 0.5) / Float(h)
                    let c = min(max(u * windowMap.y + windowMap.w + tyStep * Float(tap - 2), windowRegion.y), windowRegion.w)
                    return makeAxis(c, viewport.1)
                }
                runRows(run: run, threads: threads, out: out, y0: sy0, y1: sy1) { ty, row in
                    let ay = Int(ty - sy0) * 5
                    for (idx, tx) in (sx0..<sx1).enumerated() {
                        let ax = idx * 5
                        let v = down13 { ox, oy in
                            tap(xs.values[ax + Int(ox + 2.0)], ys.values[ay + Int(oy + 2.0)], cachedWindow)
                        }
                        row[Int(tx)] = half4(v, nearestEven: nearestEven)
                    }
                }
            } else {
                let src = down[m - 1]
                let txStep = 1.0 / Float(src.w)
                let tyStep = 1.0 / Float(src.h)
                let xs = axes((sx0..<sx1), taps: 5, scratch: scratch) { tx, tap in
                    let u = (Float(tx) + 0.5) / Float(w)
                    let c = min(max(u + txStep * Float(tap - 2), inside.x), inside.z)
                    return makeAxis(c, src.w)
                }
                let ys = axes((sy0..<sy1), taps: 5, scratch: scratch) { ty, tap in
                    let u = (Float(ty) + 0.5) / Float(h)
                    let c = min(max(u + tyStep * Float(tap - 2), inside.y), inside.w)
                    return makeAxis(c, src.h)
                }
                runRows(run: run, threads: threads, out: out, y0: sy0, y1: sy1) { ty, row in
                    let ay = Int(ty - sy0) * 5
                    let texel: (UInt32, UInt32) -> SIMD4<Float> = { x, y in src.values[Int(y * src.w + x)] }
                    for (idx, tx) in (sx0..<sx1).enumerated() {
                        let ax = idx * 5
                        let v = down13 { ox, oy in
                            tap(xs.values[ax + Int(ox + 2.0)], ys.values[ay + Int(oy + 2.0)], texel)
                        }
                        row[Int(tx)] = half4(v, nearestEven: nearestEven)
                    }
                }
            }
            down.append(out)
        }

        var coarse: Level? = nil
        for m in (0..<rec.n).reversed() {
            let (w, h) = dims(m)
            let out = Level(w: w, h: h, scratch: scratch)
            let src = coarse ?? down[rec.n]
            let fine = down[m]
            let weight: Float = (m + 1 == rec.n) ? rec.share : 1.0
            let txStep = 1.0 / Float(src.w)
            let tyStep = 1.0 / Float(src.h)
            let (sx0, sy0, sx1, sy1) = scissor(m)

            let xs = axes((sx0..<sx1), taps: 4, scratch: scratch) { tx, tap in
                let u = (Float(tx) + 0.5) / Float(w)
                if tap == 3 { return makeAxis(min(max(u, inside.x), inside.z), fine.w) }
                return makeAxis(min(max(u + txStep * Float(tap - 1), inside.x), inside.z), src.w)
            }
            let ys = axes((sy0..<sy1), taps: 4, scratch: scratch) { ty, tap in
                let u = (Float(ty) + 0.5) / Float(h)
                if tap == 3 { return makeAxis(min(max(u, inside.y), inside.w), fine.h) }
                return makeAxis(min(max(u + tyStep * Float(tap - 1), inside.y), inside.w), src.h)
            }

            runRows(run: run, threads: threads, out: out, y0: sy0, y1: sy1) { ty, row in
                let ay = Int(ty - sy0) * 4
                let coarseTexel: (UInt32, UInt32) -> SIMD4<Float> = { x, y in src.values[Int(y * src.w + x)] }
                let fineTexel: (UInt32, UInt32) -> SIMD4<Float> = { x, y in fine.values[Int(y * fine.w + x)] }
                for (idx, tx) in (sx0..<sx1).enumerated() {
                    let ax = idx * 4
                    @inline(__always)
                    func s(_ dx: Int, _ dy: Int) -> SIMD4<Float> {
                        tap(xs.values[ax + dx], ys.values[ay + dy], coarseTexel)
                    }
                    var c = s(1, 1) * 4.0
                    c = c + (((s(2, 1) + s(0, 1)) + s(1, 2)) + s(1, 0)) * 2.0
                    c = c + (((s(2, 2) + s(0, 0)) + s(2, 0)) + s(0, 2))
                    c = c / 16.0
                    let f = tap(xs.values[ax + 3], ys.values[ay + 3], fineTexel)
                    let mixed = f * (1.0 - weight) + c * weight
                    row[Int(tx)] = half4(mixed, nearestEven: nearestEven)
                }
            }
            coarse = out
        }

        let finalUp = coarse ?? down[0]
        return Blurred(
            up: finalUp,
            place: SIMD4<Float>(rec.origin.x, rec.origin.y, extent.x, extent.y)
        )
    }

}
