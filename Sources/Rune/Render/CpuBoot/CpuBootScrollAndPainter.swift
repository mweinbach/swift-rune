import Foundation
import struct RuneRef.BackdropFilterDraw
#if canImport(simd)
import simd
#endif

/// Persistent worker pool (`cpu_boot/pool.rs`), scroll-row mover (`cpu_boot/scroll.rs`),
/// incremental `CpuPainter` (`cpu_boot/painter.rs`), and top-level `CpuBoot.paint` (`cpu_boot.rs`).
public final class CpuBootPool: @unchecked Sendable {
    let rasterScratch: CpuBootRaster.ScratchPool

    public func run(extra: Int, _ job: @Sendable () -> Void) {
        runIndexed(extra: extra) { _ in job() }
    }
    #if os(WASI)
    public init(threads: Int) { rasterScratch = .init(threads: 1) }
    public var threads: Int { 1 }
    public func runIndexed(extra: Int, _ job: @Sendable (Int) -> Void) { job(0) }
    #else
    fileprivate final class SharedState: @unchecked Sendable {
        let cond = NSCondition()
        var leaving = false
        var round: UInt64 = 0
        var wanted: Int = 0
        var running: Int = 0
        var liveWorkers: Int = 0
        var currentJobPtr: UnsafePointer<@Sendable (Int) -> Void>?

        func work(index k: Int) {
            defer {
                cond.lock()
                liveWorkers = max(0, liveWorkers - 1)
                if liveWorkers == 0 {
                    cond.broadcast()
                }
                cond.unlock()
            }
            var lastRound: UInt64 = 0
            while true {
                var jobPtr: UnsafePointer<@Sendable (Int) -> Void>?
                cond.lock()
                while !leaving {
                    if round != lastRound, let ptr = currentJobPtr {
                        lastRound = round
                        if k <= wanted {
                            jobPtr = ptr
                            break
                        }
                    }
                    cond.wait()
                }
                let shouldLeave = leaving
                cond.unlock()
                if shouldLeave { return }

                jobPtr?.pointee(k)

                cond.lock()
                running -= 1
                if running == 0 {
                    cond.broadcast()
                }
                cond.unlock()
            }
        }
    }

    /// Runnable worker handle passed to custom spawn closures (`cpu_boot/pool.rs::Worker`, `#29ffe62bb`).
    public struct WorkerHandle: Sendable {
        fileprivate let shared: SharedState
        public let index: Int

        public func run() {
            shared.work(index: index)
        }
    }

    private let state: SharedState
    private let workers: [Thread]

    public convenience init(threads: Int) {
        self.init(threads: threads) { name, worker in
            let thread = Thread {
                worker.run()
            }
            thread.name = name
            thread.start()
            return thread
        }
    }

    /// Creates a pool spawning up to `max(1, threads) - 1` workers via `spawn`. Stops at the first
    /// `nil` spawn result so live worker indices stay contiguous (`Pool::new_with`, `#29ffe62bb`).
    public init(threads: Int, spawn: (String, WorkerHandle) -> Thread?) {
        let count = max(1, threads)
        // Allocate the slots only after spawning. A failed spawn may reduce
        // the pool dramatically on restricted hosts.
        let shared = SharedState()
        var workers: [Thread] = []
        for k in 1..<count {
            let worker = WorkerHandle(shared: shared, index: k)
            shared.cond.lock()
            shared.liveWorkers += 1
            shared.cond.unlock()
            guard let thread = spawn("rune-cpu-paint-\(k)", worker) else {
                shared.cond.lock()
                shared.liveWorkers = max(0, shared.liveWorkers - 1)
                shared.cond.broadcast()
                shared.cond.unlock()
                break
            }
            workers.append(thread)
        }
        self.state = shared
        self.workers = workers
        rasterScratch = .init(threads: workers.count + 1)
    }

    deinit {
        state.cond.lock()
        while state.running > 0 {
            state.cond.wait()
        }
        state.leaving = true
        state.cond.broadcast()
        while state.liveWorkers > 0 {
            state.cond.wait()
        }
        state.cond.unlock()
    }

    public var threads: Int { workers.count + 1 }

    /// The submitting thread owns slot zero. Each worker retains its own
    /// positive index for the pool's lifetime, even on smaller later draws.
    public func runIndexed(extra: Int, _ job: @Sendable (Int) -> Void) {
        let clampedExtra = min(max(0, extra), workers.count)
        if clampedExtra == 0 {
            job(0)
            return
        }
        withoutActuallyEscaping(job) { escapingJob in
            withUnsafePointer(to: escapingJob) { ptr in
                state.cond.lock()
                if state.currentJobPtr != nil || state.leaving {
                    // A job is already in flight (nested call): run in place without holding the lock (`b5d991dda`).
                    state.cond.unlock()
                    ptr.pointee(0)
                    return
                }
                state.round &+= 1
                state.wanted = clampedExtra
                state.running = clampedExtra
                state.currentJobPtr = ptr
                state.cond.broadcast()
                state.cond.unlock()

                // Guarantee every worker has finished reading `ptr` before returning (`Join` guard).
                defer {
                    state.cond.lock()
                    while state.running > 0 {
                        state.cond.wait()
                    }
                    state.currentJobPtr = nil
                    state.cond.unlock()
                }
                ptr.pointee(0)
            }
        }
    }
    #endif
}

private struct PoolThreadsExec: CpuBootIndexedExec {
    var rasterScratch: CpuBootRaster.ScratchPool { pool.rasterScratch }
    func runIndexed(_ job: @Sendable (Int) -> Void) {
        pool.runIndexed(extra: extra, job)
    }
    let pool: CpuBootPool
    let extra: Int
    var threads: Int { extra + 1 }
    func run(_ job: @Sendable () -> Void) {
        pool.run(extra: extra, job)
    }
}

/// Incremental live CPU painter (`cpu_boot::CpuPainter`).
public final class CpuPainter {
    private static let maxRects = 8
    private static let tilesPerThread = 24
    private static let instancesPerThread = 512
    private static let minScrollTiles = 16

    private struct SceneFlags: Equatable {
        let lcd: Bool
        let srgbBlend: Bool
        let nativeSurfaces: Bool
        let compositor: Bool
        let smoothing: FontSmoothing?
        let degraded: Bool
        let fadeStops: SIMD2<Float>
        let backdropFilters: [BackdropFilterDraw]
        let backdropFilterOffset: UInt32
        let hasOutlines: Bool
        let outlines: CpuBootScene.OutlineVersion?
        let half: HalfRounding
        let subpixel: RenderSubpixelGeometry
    }

    private let pool: CpuBootPool
    private var hashes: [UInt64] = []
    private var nextHashes: [UInt64] = []
    private var each: [CpuBootDamage.InstanceHash] = []
    private var size: (Int, Int) = (0, 0)
    private var stride: Int = 0
    private var dirty: [UInt32] = []
    private var prev: CpuBootScroll.Prev? = nil
    private var spareBins = CpuBootBin.Bins()
    private var binsScratch = CpuBootBin.BinsScratch()
    private var redo: [Bool] = []
    private var resets: Int = 0
    private var flags: SceneFlags? = nil
    private var clear: SIMD4<Float>?
    private var atlas = CpuBootAtlasDamage()
    private let layerCache = CpuLayerCache()
    /// Copy-on-write targets can move between painters or be restored from
    /// older value snapshots. Only the last accepted paint owns valid hashes.
    private final class PaintVersions: @unchecked Sendable {
        private let lock = NSLock()
        private var serial: UInt64 = 0
        func next() -> UInt64 {
            lock.lock()
            defer { lock.unlock() }
            serial = serial == UInt64.max - 1 ? 1 : serial + 1
            return serial
        }
    }
    private static let versions = PaintVersions()
    private var targetVersion: UInt64 = 0
    private var rectScratch = CpuBootDamage.RectScratch()

    /// Bind before generating a frame whose cached subtrees may be elided.
    /// Standalone CPU captures retain local bitmaps without taking ownership
    /// of a window's residency tracker.
    public func registerTracker(_ tracker: ResidentLayerTracker?) {
        layerCache.register(tracker)
    }

    public func syncResidentCaches(into resident: inout [UInt64: UInt64]) {
        layerCache.syncResident(into: &resident)
    }

    var scratchStats: CpuBootRaster.ScratchStats { pool.rasterScratch.stats }

    func hasRetainedSize(_ size: (Int, Int)) -> Bool {
        !hashes.isEmpty && self.size == size
    }

    private static func trimScratch<T>(_ values: inout [T], peak: Int) {
        let oversized = values.capacity / 2 > peak
        values.removeAll(keepingCapacity: !oversized)
        if oversized { values.reserveCapacity(peak) }
    }

    private static func trimLive<T>(_ values: inout [T], floor: Int = 0) {
        guard values.capacity > floor && values.capacity / 2 > values.count else { return }
        var smaller = [T]()
        smaller.reserveCapacity(values.count)
        smaller.append(contentsOf: values)
        values = smaller
    }

    public func trimUnused() {
        let tiles = hashes.count
        Self.trimScratch(&dirty, peak: tiles)
        Self.trimScratch(&marked, peak: tiles)
        Self.trimScratch(&redo, peak: tiles)
        Self.trimScratch(&nextHashes, peak: tiles)
        Self.trimScratch(&changed, peak: CpuBootPatch.limit)
        Self.trimLive(&hashes)
        Self.trimLive(&each)
        if prev != nil { Self.trimLive(&prev!.instances) }
        pool.rasterScratch.trim()
        patch.trim()
        rectScratch.trimUnused()
        layerCache.trimUnused()
        atlas.trimImageStamps()
    }

    public func imageStampStats() -> ImageStampStats { atlas.imageStats }
    public func resetImageStampStats() { atlas.resetImageStats() }

    /// Whether a layer from the most recent frame was released.
    @discardableResult
    public func giveBack(all: Bool = false) -> Bool {
        pool.rasterScratch.giveBack(all: all)
        rectScratch = .init()
        patch = CpuBootPatch()
        if all { atlas.clearImageStamps() }
        else { atlas.trimImageStamps(grace: 1) }
        let dropped = layerCache.giveBack(all: all)
        // Rest drops the edit and scroll histories. A visible window may
        // still compare the retained target's tile hashes on its next draw.
        prev = nil
        spareBins = .init()
        binsScratch = .init()
        dirty = []
        nextHashes = []
        each = []
        changed = []
        marked = []
        redo = []
        if dropped {
            atlas.clearImageStamps()
            hashes = []
        }
        if all {
            hashes = []
            flags = nil
            size = (0, 0)
            stride = 0
            clear = nil
            targetVersion = 0
        } else {
            Self.trimLive(&hashes, floor: 256)
        }
        return dropped
    }

    public func setCacheBudget(_ bytes: UInt64) { layerCache.setBudget(bytes) }
    public func layerCacheStats() -> CpuLayerCacheStats { layerCache.stats }

    private var changed: [UInt32] = []
    private var marked: [Bool] = []
    private var patch = CpuBootPatch()
    #if DEBUG
    private(set) var lastPatchCount = 0
    var retainedBins: CpuBootBin.Bins? { prev?.bins }
    #endif

    public init(threads: Int = 4) {
        self.pool = CpuBootPool(threads: threads)
    }

    func attachMasks(to atlas: GlyphAtlas) {
        CpuBoot.attachText(atlas)
        atlas.fillMasks(on: pool)
    }

    /// Paints queued atlas masks using this painter's persistent workers.
    @discardableResult
    public func fillMasks(_ atlas: GlyphAtlas) -> CpuBoot.FillReport {
        atlas.materializePendingMasks(on: pool, threads: pool.threads)
    }

    public func forget() {
        pool.rasterScratch.blur.releaseAll()
        dirty.removeAll(keepingCapacity: true)
        marked.removeAll(keepingCapacity: true)
        changed.removeAll(keepingCapacity: true)
        patch.reset()
        hashes.removeAll(keepingCapacity: true)
        if let oldPrev = prev {
            spareBins = oldPrev.bins
            spareBins.clear()
        } else {
            spareBins.clear()
        }
        binsScratch.clear()
        redo.removeAll(keepingCapacity: true)
        prev = nil
        flags = nil
        clear = nil
        atlas = CpuBootAtlasDamage()
    }

    private func sceneFlags(_ scene: CpuBootScene) -> SceneFlags {
        SceneFlags(
            lcd: scene.lcd,
            srgbBlend: scene.srgbBlend,
            nativeSurfaces: scene.nativeSurfaces,
            compositor: scene.compositor,
            smoothing: scene.smoothing,
            degraded: scene.allowsDegraded,
            fadeStops: scene.fadeStops,
            backdropFilters: scene.backdropFilters,
            backdropFilterOffset: scene.backdropFilterOffset,
            hasOutlines: scene.outlines != nil,
            outlines: scene.outlineVersion,
            half: scene.half,
            subpixel: scene.subpixelGeometry
        )
    }

    /// A backdrop blur samples its entire source region. If any sampled
    /// tile changed, that region must be restored from the underlying scene
    /// before blurring. Follow overlaps even against the paint order.
    static func propagateBlurDamage(_ bins: CpuBootBin.Bins, dirty: inout [Bool]) {
        guard !bins.blurs.isEmpty else { return }
        for _ in 0..<min(bins.blurs.count, dirty.count) {
            var expanded = false
            for (_, blur) in bins.blurs {
                let tiles = CpuBootBin.regionTiles(blur.region, cols: bins.cols, rows: bins.rows)
                guard tiles.contains(where: { dirty[$0] }) else { continue }
                for tile in tiles where !dirty[tile] {
                    dirty[tile] = true
                    expanded = true
                }
            }
            if !expanded { break }
        }
    }

    /// Dense edits confined to a few tiles can cost more than a sparse
    /// desktop redraw. Use both the affected area and the binned draw count.
    static func rasterExtraThreads(_ threads: Int, dirty: [UInt32], bins: CpuBootBin.Bins) -> Int {
        let workers = min(threads, dirty.count) - 1
        guard workers > 0 else { return 0 }
        let byTiles = dirty.count / tilesPerThread
        if byTiles >= workers { return workers }
        let instances = dirty.reduce(0) { $0 + bins.tile(Int($1)).count }
        return min(workers, max(byTiles, instances / instancesPerThread))
    }

    /// Isolated captures borrow only the worker pool. Their transparent
    /// scratch target must never enter the window damage history or publish
    /// the scratch runtime's layer identities to the host.
    func capturePreparedSubtree(_ scene: CpuBootScene, into target: inout CpuBootTarget) throws {
        try CpuBoot.checkTarget(scene: scene, target: target)
        if let why = scene.blockingNeedsGpu() { throw why }
        let bins = CpuBootBin.Bins.build(for: scene)
        let tiles = (0..<bins.tileCount).map(UInt32.init)
        let extra = Self.rasterExtraThreads(pool.threads, dirty: tiles, bins: bins)
        _ = CpuBootRaster.run(scene: scene, bins: bins, target: &target, tiles: tiles,
                              exec: PoolThreadsExec(pool: pool, extra: extra),
                              wide: PoolThreadsExec(pool: pool, extra: max(0, pool.threads - 1)))
    }

    public func paint(_ scene: CpuBootScene, into target: inout CpuBootTarget) throws -> CpuBootPainted {
        try CpuBoot.checkTarget(scene: scene, target: target)
        let start = RuneExecutionContext.uptimeNanoseconds

        #if DEBUG
        lastPatchCount = 0
        #endif
        let currentFlags = sceneFlags(scene)
        let sameInstances = matchesPreviousInstances(scene.instances)
        // A GPU-only frame never reached the target. Keep the last accepted atlas and tile hashes.
        if flags != currentFlags || !sameInstances || atlas.glyphBackingMayBeMissing(scene),
           let why = scene.blockingNeedsGpu() { throw why }
        if !target.retains(targetVersion) { forget() }
        defer {
            targetVersion = Self.versions.next()
            target.markPainted(targetVersion)
        }
        let atlasChanged = atlas.update(scene)
        let sameClear = clear.map {
            unsafeBitCast($0, to: SIMD4<UInt32>.self) == unsafeBitCast(scene.clear, to: SIMD4<UInt32>.self)
        } ?? false
        if flags == currentFlags, sameClear,
           let fast = tryLocalizedPatch(scene, target: &target, start: start, atlasChanged: atlasChanged,
                                    sameInstances: sameInstances) {
            return fast
        }
        if flags != currentFlags { hashes.removeAll(keepingCapacity: true) }
        flags = currentFlags
        clear = scene.clear

        var bins = spareBins
        spareBins = CpuBootBin.Bins()
        let wide = PoolThreadsExec(pool: pool, extra: max(0, pool.threads - 1))
        bins.refill(for: scene, scratch: &binsScratch, cache: layerCache, wide: wide, atlas: &atlas)
        let binned = RuneExecutionContext.uptimeNanoseconds

        CpuBootDamage.hashes(scene, bins: bins, atlas: &atlas, into: &each, exec: wide)
        CpuBootDamage.tileHashes(scene, bins: bins, each: each, into: &nextHashes, exec: wide)

        if stride != target.stride {
            hashes.removeAll()
        }
        dirty.removeAll(keepingCapacity: true)
        let all = hashes.isEmpty
        let resized = size != scene.size
        let oldSize = size
        let ocols = (UInt32(max(0, oldSize.0)) + CpuBootBin.tileW - 1) / CpuBootBin.tileW

        func whole(_ tx: UInt32, _ ty: UInt32, _ s: (Int, Int)) -> Bool {
            Int((tx + 1) * CpuBootBin.tileW) <= s.0 && Int((ty + 1) * CpuBootBin.tileH) <= s.1
        }
        func before(_ t: Int) -> UInt64? {
            if all { return nil }
            if !resized { return hashes[t] }
            let tx = UInt32(t) % bins.cols
            let ty = UInt32(t) / bins.cols
            guard whole(tx, ty, oldSize) && whole(tx, ty, scene.size) else { return nil }
            return hashes[Int(ty * ocols + tx)]
        }
        func hashChanged(_ t: Int) -> Bool { before(t) != nextHashes[t] }

        redo.removeAll(keepingCapacity: true)
        redo.reserveCapacity(nextHashes.count)
        for tile in nextHashes.indices { redo.append(hashChanged(tile)) }
        if !all { Self.propagateBlurDamage(bins, dirty: &redo) }
        let byHash = redo.reduce(0) { $0 + ($1 ? 1 : 0) }

        let planning = RuneExecutionContext.uptimeNanoseconds
        let currentSamples = CpuBootScroll.Prev.collectSamples(scene.instances, atlas: &atlas)
        let candidateShift: CpuBootScroll.Shift?
        if all || resized || !sameClear || byHash < Self.minScrollTiles {
            candidateShift = nil
        } else if let prev {
            candidateShift = CpuBootScroll.plan(
                prev: prev,
                scene: scene,
                bins: bins,
                exec: PoolThreadsExec(pool: pool, extra: max(0, pool.threads - 1)),
                samples: atlasChanged ? currentSamples : nil
            )
        } else {
            candidateShift = nil
        }

        func touched(_ s: CpuBootScroll.Shift, _ t: Int) -> Bool {
            let tx = UInt32(t) % bins.cols
            let ty = UInt32(t) / bins.cols
            return tx * CpuBootBin.tileW < s.rect[2]
                && (tx + 1) * CpuBootBin.tileW > s.rect[0]
                && ty * CpuBootBin.tileH < s.rect[3]
                && (ty + 1) * CpuBootBin.tileH > s.rect[1]
        }
        var shift = candidateShift
        if let proposed = shift {
            marked.removeAll(keepingCapacity: true)
            marked.reserveCapacity(redo.count)
            for tile in redo.indices {
                marked.append(touched(proposed, tile) ? bins.quiet[tile] || !proposed.clean[tile] : redo[tile])
            }
            Self.propagateBlurDamage(bins, dirty: &marked)
            let byShift = marked.reduce(0) { $0 + ($1 ? 1 : 0) }
            if byShift >= byHash { shift = nil }
        }

        let moving = RuneExecutionContext.uptimeNanoseconds
        if let shift {
            let cleanCount = shift.clean.reduce(0) { $0 + ($1 ? 1 : 0) }
            let movers = min(cleanCount / Self.tilesPerThread, max(0, pool.threads - 1))
            CpuBootScroll.moveTiles(
                exec: PoolThreadsExec(pool: pool, extra: movers),
                target: &target,
                size: scene.size,
                cols: bins.cols,
                clean: shift.clean,
                dx: shift.dx,
                dy: shift.dy
            )
        }
        let moved = RuneExecutionContext.uptimeNanoseconds

        for t in nextHashes.indices where (shift == nil ? redo[t] : marked[t]) {
            dirty.append(UInt32(t))
        }
        swap(&hashes, &nextHashes)
        size = scene.size
        stride = target.stride
        resets = scene.atlasResets

        let hashed = RuneExecutionContext.uptimeNanoseconds
        let extra = Self.rasterExtraThreads(pool.threads, dirty: dirty, bins: bins)
        var report = CpuBootRaster.run(
            scene: scene,
            bins: bins,
            target: &target,
            tiles: dirty,
            exec: PoolThreadsExec(pool: pool, extra: extra),
            wide: wide,
            cached: layerCache.snapshot(for: bins)
        )
        let done = RuneExecutionContext.uptimeNanoseconds
        report.binNs = binned &- start
        report.rasterNs = done &- hashed
        report.totalNs = done &- start
        report.tiles = bins.tileCount
        report.binned = bins.totalBinned
        report.culled = bins.culled

        let dirtyRects = CpuBootDamage.rects(dirtyTiles: dirty, cols: bins.cols, size: scene.size,
                                             maxRects: Self.maxRects, scratch: &rectScratch)
        // Include only tiles proven to have moved. The scroll clip may have
        // partial edges, outside the source range that can be self-copied.
        var movedRect: [UInt32]?
        if let shift {
            var x0 = UInt32.max, y0 = UInt32.max, x1: UInt32 = 0, y1: UInt32 = 0
            for t in shift.clean.indices where shift.clean[t] && !bins.quiet[t] && touched(shift, t) {
                let tx = UInt32(t) % bins.cols, ty = UInt32(t) / bins.cols
                x0 = min(x0, tx * CpuBootBin.tileW)
                y0 = min(y0, ty * CpuBootBin.tileH)
                x1 = max(x1, min((tx + 1) * CpuBootBin.tileW, UInt32(scene.size.0)))
                y1 = max(y1, min((ty + 1) * CpuBootBin.tileH, UInt32(scene.size.1)))
            }
            if x0 < x1 && y0 < y1 { movedRect = [x0, y0, x1, y1] }
        }
        var rects = dirtyRects
        var scrolled: (Int32, Int)?
        if let movedRect, let shift {
            CpuBootDamage.add(movedRect, to: &rects, maxRects: Self.maxRects)
            scrolled = (shift.dy, Int(movedRect[1]))
        }
        if var previous = prev {
            spareBins = previous.bins
            previous.instances.removeAll(keepingCapacity: true)
            previous.instances.append(contentsOf: scene.instances)
            previous.bins = bins
            previous.samples = currentSamples
            previous.atlasResets = scene.atlasResets
            prev = previous
        } else {
            prev = CpuBootScroll.Prev(instances: scene.instances, bins: bins,
                                      atlasResets: scene.atlasResets, samples: currentSamples)
        }

        return CpuBootPainted(
            dirtyTiles: dirty.count,
            tiles: report.tiles,
            rects: rects,
            scrolled: scrolled,
            scrolledRect: movedRect,
            scrollDX: shift?.dx ?? 0,
            dirtyRects: movedRect == nil ? nil : dirtyRects,
            hashNs: hashed &- binned,
            planNs: moving &- planning,
            moveNs: moved &- moving,
            report: report
        )
    }

    private func matchesPreviousInstances(_ instances: [RenderInstance]) -> Bool {
        guard let previous = prev?.instances, instances.count == previous.count else { return false }
        return instances.withUnsafeBytes { lhs in
            previous.withUnsafeBytes { rhs in
                lhs.isEmpty || lhs.baseAddress == rhs.baseAddress || memcmp(lhs.baseAddress!, rhs.baseAddress!, lhs.count) == 0
            }
        }
    }

    private func tryLocalizedPatch(
        _ scene: CpuBootScene,
        target: inout CpuBootTarget,
        start: UInt64,
        atlasChanged: Bool,
        sameInstances: Bool
    ) -> CpuBootPainted? {
        guard var prev else { return nil }
        if hashes.isEmpty || hashes.count != prev.bins.tileCount || each.count != scene.instances.count
            || size != scene.size
            || stride != target.stride
            || prev.instances.count != scene.instances.count
            || resets != scene.atlasResets {
            return nil
        }

        for layer in prev.bins.layers {
            if let ref = layer.cacheRef, !layerCache.contains(ref) { return nil }
        }
        if !atlasChanged && sameInstances {
            let elapsed = RuneExecutionContext.uptimeNanoseconds &- start
            var report = CpuBootReport()
            report.totalNs = elapsed
            report.tiles = prev.bins.tileCount
            report.countLayers(prev.bins)
            return CpuBootPainted(
                dirtyTiles: 0,
                tiles: report.tiles,
                rects: [],
                scrolled: nil,
                hashNs: elapsed,
                planNs: 0,
                moveNs: 0,
                report: report
            )
        }

        changed.removeAll(keepingCapacity: true)
        patch.reset()
        for n in 0..<scene.instances.count {
            let newInst = scene.instances[n]
            let oldInst = prev.instances[n]
            var newCopy = newInst
            var oldCopy = oldInst
            let instEqual = withUnsafeBytes(of: &newCopy) { a in
                withUnsafeBytes(of: &oldCopy) { b in
                    memcmp(a.baseAddress!, b.baseAddress!, MemoryLayout<RenderInstance>.size) == 0
                }
            }
            let sampled = newInst.params.y == KIND_IMAGE || newInst.params.y == KIND_GLYPH
            let same = instEqual && !(sampled && atlasChanged
                && CpuBootDamage.hashInstance(scene, bins: prev.bins, index: n, atlas: &atlas) != each[n])
            if same { continue }
            guard changed.count < CpuBootPatch.limit else { return nil }
            if isRecolour(newInst, oldInst) {
                if prev.bins.layers.contains(where: {
                    ($0.turn != nil || $0.cacheRef != nil || $0.show.isInlineCutout)
                        && Int($0.begin) < n && n < Int($0.end)
                }) { return nil }
                patch.appendRecolor(prev.bins.bounds[n])
            } else {
                guard !prev.bins.layers.contains(where: { Int($0.begin) < n && n < Int($0.end) }),
                      patch.appendMovement(newInst, old: oldInst, oldBounds: prev.bins.bounds[n],
                                           size: scene.size, bins: prev.bins) else { return nil }
            }
            changed.append(UInt32(n))
        }
        guard patch.plan(prev.bins, changes: changed, dirty: &dirty, marked: &marked) else { return nil }
        // Release the second reference before mutation so the retained CSR
        // buffers and samples can be updated in place.
        self.prev = nil
        patch.apply(changed, to: &prev.bins, spare: &spareBins)
        let bins = prev.bins
        let tiles = bins.tileCount
        for id in changed {
            let idx = Int(id)
            let inst = scene.instances[idx]
            each[idx] = CpuBootDamage.hashInstance(scene, bins: bins, index: idx, atlas: &atlas)
            if inst.params.y == KIND_IMAGE || inst.params.y == KIND_GLYPH {
                prev.samples[id] = atlas.sample(inst)
            } else {
                prev.samples.removeValue(forKey: id)
            }
            prev.instances[idx] = inst
        }
        self.prev = prev
        #if DEBUG
        lastPatchCount = changed.count
        #endif
        for t in dirty {
            hashes[Int(t)] = CpuBootDamage.rehashTile(scene: scene, bins: bins, each: each, tile: Int(t))
        }
        let hashed = RuneExecutionContext.uptimeNanoseconds
        let extra = Self.rasterExtraThreads(pool.threads, dirty: dirty, bins: bins)
        var report: CpuBootReport
        if dirty.isEmpty {
            report = CpuBootReport()
        } else {
            report = CpuBootRaster.run(
                scene: scene,
                bins: bins,
                target: &target,
                tiles: dirty,
                exec: PoolThreadsExec(pool: pool, extra: extra),
                wide: PoolThreadsExec(pool: pool, extra: max(0, pool.threads - 1)),
                cached: layerCache.snapshot(for: bins)
            )
        }
        let done = RuneExecutionContext.uptimeNanoseconds
        report.rasterNs = done &- hashed
        report.totalNs = done &- start
        report.tiles = tiles
        let rects = CpuBootDamage.rects(dirtyTiles: dirty, cols: bins.cols, size: scene.size,
                                             maxRects: Self.maxRects, scratch: &rectScratch)
        return CpuBootPainted(
            dirtyTiles: dirty.count,
            tiles: tiles,
            rects: rects,
            scrolled: nil,
            hashNs: hashed &- start,
            planNs: 0,
            moveNs: 0,
            report: report
        )
    }

    private func isRecolour(_ newInst: RenderInstance, _ oldInst: RenderInstance) -> Bool {
        let kind = newInst.params.y
        guard CpuBootPatch.safeKind(kind) else { return false }
        let k = UInt32(kind)
        let borderChanges = (k == 0 || k == 4 || k == 10 || k == 11)
        let shadingWChanges = (k == 0 || k == 2)
        var nc = newInst
        var oc = oldInst
        let sameWords = withUnsafeBytes(of: &nc) { ra in
            withUnsafeBytes(of: &oc) { rb in
                let a = ra.bindMemory(to: UInt32.self)
                let b = rb.bindMemory(to: UInt32.self)
                for idx in 0..<32 {
                    if idx >= 8 && idx < 12 { continue }
                    if idx >= 12 && idx < 16 && borderChanges { continue }
                    if idx == 19 && shadingWChanges { continue }
                    if a[idx] != b[idx] { return false }
                }
                return true
            }
        }
        return sameWords && CpuBootBin.opaqueBox(newInst) == CpuBootBin.opaqueBox(oldInst)
    }
}

/// Top-level one-shot CPU boot entry point (`cpu_boot::paint`).
public enum CpuBoot {
    /// Take back an atlas even if the previous GPU refused its optional outline shader.
    public static func attachText(_ atlas: GlyphAtlas) {
        atlas.withOutlineStore {
            $0.setSupport(.drawn)
            $0.setMaxTextureRows(OutlineStore.maxRows)
        }
    }

    public static func checkTarget(scene: CpuBootScene, target: CpuBootTarget) throws {
        if target.width != scene.size.0
            || target.height != scene.size.1
            || target.stride < scene.size.0 * 4
            || (scene.size.1 > 0 && target.pixels.count < scene.size.1 * target.stride) {
            throw NeedsGpu.target
        }
    }

    public static func paint(
        _ scene: CpuBootScene,
        into target: inout CpuBootTarget,
        threads: Int = 1
    ) throws -> CpuBootReport {
        try checkTarget(scene: scene, target: target)
        if let why = scene.blockingNeedsGpu() {
            throw why
        }
        let started = RuneExecutionContext.uptimeNanoseconds
        let bins = CpuBootBin.Bins.build(for: scene)
        let binned = RuneExecutionContext.uptimeNanoseconds
        let exec = CpuBootSpawnExec(threads)
        let allTiles = (0..<UInt32(bins.tileCount)).map { $0 }
        var report = CpuBootRaster.run(
            scene: scene,
            bins: bins,
            target: &target,
            tiles: allTiles,
            exec: exec,
            wide: exec
        )
        let done = RuneExecutionContext.uptimeNanoseconds
        report.binNs = binned &- started
        report.rasterNs = done &- binned
        report.totalNs = done &- started
        report.tiles = bins.tileCount
        report.binned = bins.totalBinned
        report.culled = bins.culled
        return report
    }
}
