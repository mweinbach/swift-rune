#if canImport(CRuneGL)
import CRuneGL
import Foundation

/// Binds a renderer's retained textures to one runtime at a time. An inactive
/// runtime never omits geometry on the strength of another window's textures.
final class PortableGLLayerCache {
    private let cpu = RenderHeapStorage(RenderHeapStorage.layers)
    var cpuGaugeBytes: Int { cpu.bytes }

    func syncGauge(_ handle: OpaquePointer) {
        var bytes = Int(clamping: rune_gl_layer_cpu_bytes(handle))
        bytes += blurPlanning.cpuBytes + RenderHeapStorage.mapBytes(monolithic)
        bytes += RenderHeapStorage.mapBytes(retained) + RenderHeapStorage.mapBytes(tiled)
        if let scan = keptPlan?.scan {
            bytes += DamageMemory.bytes(scan.scopes) + DamageMemory.bytes(scan.effects)
            bytes += DamageMemory.bytes(scan.topScopes) + RenderHeapStorage.mapBytes(scan.indices)
        }
        cpu.set(bytes)
    }

    private weak var tracker: ResidentLayerTracker?
    private var hasRuntime = false
    private var publishedGeneration: UInt64?
    private var images = LayerImageDependencies()
    private var retained: [TileKey: RetainedTileInfo] = [:]
    private var monolithic: [UInt64: MonolithicCacheInfo] = [:]
    private var tiled: [UInt64: ResidentTileEntry] = [:]
    private struct KeptPlan {
        var key: LayerPlanGuard
        var scan: LayerScopeScan
    }
    private var keptPlan: KeptPlan?
    private(set) var keptFrames: UInt64 = 0
    private var blurPlanning = BlurAtlasPlan.Scratch()
    func discardPlan() {
        keptPlan = nil
        blurPlanning = .init()
    }

    var precision: LayerPrecision = .matchSurface
    var srgbBlend = true
    var format: GpuTextureFormat = .rgba16Float

    func bind(_ next: ResidentLayerTracker?, handle: OpaquePointer) {
        if tracker !== next || hasRuntime != (next != nil) {
            discardPlan()
            tracker?.release(self)
            rune_gl_layer_cache_clear(handle)
            retained.removeAll()
            monolithic.removeAll()
            tiled.removeAll()
            tracker = next
            hasRuntime = next != nil
        }
        if next?.acquire(for: self) == true {
            publishedGeneration = nil
            synchronize(handle)
        }
    }

    func invalidateImages(_ pages: Set<Int>?, handle: OpaquePointer) {
        if hasRuntime && pages == nil {
            rune_gl_layer_cache_clear(handle)
            synchronize(handle)
            return
        }
        let removals = images.affected(by: pages)
        guard !removals.isEmpty else { return }
        for (node, signature) in removals {
            rune_gl_layer_cache_remove(handle, RuneGLCachedLayer(key: node, signature: signature))
        }
        synchronize(handle)
    }

    func validateImages(in frame: RenderFrame, handle: OpaquePointer) {
        invalidateImages(images.changed(in: frame), handle: handle)
    }

    func synchronize(_ handle: OpaquePointer, frame: RenderFrame? = nil, direct: Bool = false) {
        defer { syncGauge(handle) }
        let stats = rune_gl_layer_cache_stats(handle)
        guard stats.generation != publishedGeneration else { return }
        discardPlan()
        let count = Int(stats.count)
        var items = [RuneGLCachedTexture](repeating: RuneGLCachedTexture(), count: count)
        _ = items.withUnsafeMutableBufferPointer {
            rune_gl_layer_textures(handle, $0.baseAddress, $0.count)
        }
        var resident = [UInt64: UInt64](minimumCapacity: count)
        retained.removeAll(keepingCapacity: count > 0)
        monolithic.removeAll(keepingCapacity: count > 0)
        for item in items {
            let id = item.id
            resident[id.key] = id.signature
            if item.tile_size == 0 {
                monolithic[id.key] = MonolithicCacheInfo(signature: id.signature, bytes: item.bytes)
            } else {
                let key = TileKey(node: id.key, signature: id.signature, col: item.col, row: item.row)
                retained[key] = RetainedTileInfo(key: key, tileSize: item.tile_size,
                    layerSize: SIMD2(item.layer_width, item.layer_height), contentSize: SIMD2(item.width, item.height),
                    bytes: item.bytes)
            }
        }
        tiled = retained.values.residentTileEntries()
        if let frame, direct || frame.residentTracker == nil {
            images.record(frame, direct: direct, resident: resident)
        } else {
            images.trim(retaining: resident)
        }
        tracker?.publish(resident, tiles: tiled, from: self)
        publishedGeneration = stats.generation
    }

    func hasTileSet(node: UInt64, signature: UInt64) -> Bool {
        tiled[node]?.signature == signature
    }

    /// Build the placement and draw lists only when the existing page
    /// batch pass found a layer. The native renderer pins all resident
    /// hits before the first admission, including hits later in the frame.
    func withTiles(_ frame: RenderFrame, firstLayer: Int?, handle: OpaquePointer,
                   directImages: Bool, reuse: Bool, unchanged: Bool, errorGeneration: UInt64,
                   shaderSource: (String) throws -> String,
                   draw: () throws -> Void) throws {
        let previous = keptPlan
        discardPlan()
        guard let firstLayer else { return try draw() }
        let limits = rune_gl_layer_limits(handle)
        var key = reuse ? LayerPlanGuard(frame: frame,
            geometry: unchanged ? previous?.key.geometry ?? UploadSerial.next() : UploadSerial.next(),
            viewport: (frame.width, frame.height), format: frame.srgbBlend ? 0 : 1,
            storage: format, cacheBudget: limits.budget, bindings: errorGeneration) : nil
        let scan: LayerScopeScan
        let needsTiles: Bool
        if let previous, previous.key == key {
            scan = previous.scan
            keptFrames &+= 1
            needsTiles = false
        } else {
            if let old = previous?.key, key?.geometry == old.geometry {
                // Geometry matched but a policy, format or binding changed.
                // Give the C planner a new, renderer-local receipt as well.
                key = LayerPlanGuard(frame: frame, geometry: UploadSerial.next(),
                    viewport: (frame.width, frame.height), format: frame.srgbBlend ? 0 : 1,
                    storage: format, cacheBudget: limits.budget, bindings: errorGeneration)
            }
            let hasCache = frame.instances[firstLayer...].contains {
                $0.params.y == KIND_LAYER && $0.params.w == 1
            }
            guard hasCache || reuse else { return try draw() }
            scan = LayerScopeScan(instances: frame.instances,
                viewport: SIMD2(Float(frame.width), Float(frame.height)),
                retained: hasCache ? monolithic.mapValues { $0.signature } : [:],
                motionBlurs: frame.layerMotionBlurs, dropShadows: frame.layerDropShadows)
            // Do not carry a miss or a tiled plan into the next submission.
            // Both can change shape as textures are admitted or evicted.
            needsTiles = hasCache && scan.scopes.contains { scope in
                guard let (node, signature) = scope.cache else { return false }
                return monolithic[node]?.signature != signature
            }
            if needsTiles || scan.scopes.count > MAX_RETAINED_TARGETS { key = nil }
        }
        let stamps = reuse ? LayerRenderReuse.signatures(
            frame, scopes: scan.scopes, format: format, directImages: directImages) : []
        try stamps.withUnsafeBytes { bytes in
            rune_gl_frame_layer_plan(handle, key?.geometry ?? 0)
            rune_gl_frame_layer_content(handle, bytes.bindMemory(to: UInt64.self).baseAddress, stamps.count)
            defer {
                rune_gl_frame_layer_content(handle, nil, 0)
                rune_gl_frame_layer_plan(handle, 0)
            }
            try withBlurAtlas(frame, scan: scan, handle: handle, enabled: reuse, format: format,
                              directImages: directImages, shaderSource: shaderSource) {
                try withCutouts(frame, scan: scan, handle: handle, enabled: reuse, shaderSource: shaderSource) {
                    if needsTiles { try withRetainedTiles(frame, scan: scan, handle: handle, draw: draw) }
                    else { try draw() }
                }
            }
        }
        if let key { keptPlan = KeptPlan(key: key, scan: scan) }
    }

    private func withRetainedTiles(_ frame: RenderFrame, scan: LayerScopeScan, handle: OpaquePointer,
                                   draw: () throws -> Void) throws {
        let limits = rune_gl_layer_limits(handle)
        guard limits.budget > 0 else { return try draw() }
        let plan = TiledFramePlan(scan: scan, surfacePositions: frame.surfaces.map { $0.beforeInstance },
            retained: retained, monolithic: monolithic, budget: limits.budget,
            maxDimension: limits.dimension, bpp: UInt64(limits.bytes_per_pixel))
        var jobs: [RuneGLTileJob] = []
        var runs: [RuneGLTileRun] = []
        jobs.reserveCapacity(plan.reservedTargets)
        for candidate in plan.accepted {
            let layer = scan.scopes[candidate.layerIndex]
            let work = candidate.work(instances: frame.instances, scopes: scan.scopes, retained: retained)
            guard work.count == candidate.grid.visibleCount else {
                throw PortableGLRenderer.RenderError("Missing visible Rune layer tiles. Rebuild the frame on its drawing context.")
            }
            for item in work {
                let p = item.placement
                let start = runs.count
                if let dirty = item.runs {
                    for batch in dirty {
                        guard let scissor = batch.scissor(in: p) else { continue }
                        runs.append(RuneGLTileRun(first: batch.range.lowerBound, count: UInt32(batch.range.count),
                            left: scissor.x, top: scissor.y, width: scissor.z, height: scissor.w))
                    }
                }
                guard let runStart = UInt32(exactly: start), let count = UInt32(exactly: runs.count - start) else {
                    throw PortableGLRenderer.RenderError("Rune tile draw list exceeds the supported range")
                }
                let texture = RuneGLCachedTexture(
                    id: RuneGLCachedLayer(key: candidate.node, signature: candidate.signature),
                    bytes: 0, tile_size: candidate.grid.tileSize, layer_width: candidate.grid.layerSize.x,
                    layer_height: candidate.grid.layerSize.y, col: p.col, row: p.row,
                    width: p.contentSize.x, height: p.contentSize.y)
                jobs.append(RuneGLTileJob(texture: texture, x: Int32(p.rect.x), y: Int32(p.rect.y),
                    marker: layer.begin, end: layer.end, first_run: runStart, run_count: count,
                    render: item.runs == nil ? 0 : 1))
            }
        }
        if !plan.rejectedNodes.isEmpty {
            for node in plan.rejectedNodes {
                guard let prior = tiled[node] else { continue }
                if frame.elidedLayers.contains(where: { $0.node == node }) {
                    throw PortableGLRenderer.RenderError("Missing Rune layer tile plan. Rebuild the frame on its drawing context.")
                }
                rune_gl_layer_cache_remove(handle, RuneGLCachedLayer(key: node, signature: prior.signature))
            }
        }
        if jobs.isEmpty { return try draw() }
        try jobs.withUnsafeBufferPointer { jobTable in
            try runs.withUnsafeBufferPointer { runTable in
                rune_gl_frame_tiles(handle, jobTable.baseAddress, jobTable.count, runTable.baseAddress, runTable.count)
                defer { rune_gl_frame_tiles(handle, nil, 0, nil, 0) }
                try draw()
            }
        }
    }

    func unbind() {
        cpu.set(0)
        discardPlan()
        tracker?.release(self)
        tracker = nil
        hasRuntime = false
        images = LayerImageDependencies()
        monolithic.removeAll()
        retained.removeAll()
        tiled.removeAll()
        publishedGeneration = nil
    }
}
#endif

#if canImport(CRuneGL)
extension PortableGLLayerCache {
    private struct CutoutRecord {
        let indices: SIMD4<UInt32>
        let clip: SIMD4<Float>
        let low: SIMD4<Float>
        let high: SIMD4<Float>
        let holes: InlineCutoutHoles

        init(_ draw: InlineCutoutDraw) {
            indices = SIMD4(draw.layerInstance, draw.leafInstance, draw.imagePage, 0)
            clip = draw.layerClip
            low = SIMD4<Float>(draw.layerFade & SIMD4(repeating: 0xffff))
            high = SIMD4<Float>(draw.layerFade &>> 16)
            holes = draw.holes
        }
    }


    private func withBlurAtlas(_ frame: RenderFrame, scan: LayerScopeScan, handle: OpaquePointer,
                               enabled: Bool, format: GpuTextureFormat, directImages: Bool,
                               shaderSource: (String) throws -> String,
                               draw: () throws -> Void) throws {
        guard enabled, scan.scopes.contains(where: { $0.blur > 0 }),
              ShaderSourceRegistry.shared.override(named: "frame_blur.frag") == nil else { return try draw() }
        let positions = frame.surfaces.map { $0.beforeInstance }
        let plan = BlurAtlasPlan(scopes: scan.scopes, effects: scan.effects, surfacePositions: positions,
                                 maxDimension: rune_gl_layer_limits(handle).dimension, scratch: &blurPlanning)
        guard !plan.pages.isEmpty else { return try draw() }
        let ready = rune_gl_prepare_blur_atlas(handle, nil, nil)
        if ready != 1 {
            let define = "#define RUNE_BLUR_ATLAS 1\n"
            guard ready == 0,
                  let vertex = try? shaderSource("frame.vert"),
                  let fragment = try? shaderSource("frame.frag"),
                  rune_gl_prepare_blur_atlas(handle, define + vertex, define + fragment) == 1
            else { return try draw() }
        }
        let stamps = LayerRenderReuse.atlasSignatures(frame, scopes: scan.scopes, plan: plan,
                                                      format: format, directImages: directImages)
        let batch = BlurAtlasBatch(plan: plan, scopes: scan.scopes, instances: frame.instances,
                                   surfacePositions: positions, stamps: stamps)
        precondition(MemoryLayout<BlurAtlasBatch.Run>.stride == 48)
        try batch.commands.withUnsafeBytes { runs in
            try batch.instances.withUnsafeBytes { records in
                rune_gl_frame_blur_atlas(handle, runs.bindMemory(to: UInt32.self).baseAddress,
                                         batch.commands.count, batch.firstComposite,
                                         records.baseAddress, batch.instances.count)
                defer { rune_gl_frame_blur_atlas(handle, nil, 0, 0, nil, 0) }
                try draw()
            }
        }
    }

    private func withCutouts(_ frame: RenderFrame, scan: LayerScopeScan, handle: OpaquePointer,
                             enabled: Bool, shaderSource: (String) throws -> String,
                             draw: () throws -> Void) throws {
        guard enabled else { return try draw() }
        var plan = scan.scopes
        let leaves = InlineCutoutDraw.prepare(frame, plan: &plan)
        guard !leaves.isEmpty else { return try draw() }
        let ready = rune_gl_prepare_cutout(handle, nil, nil)
        if ready != 1 {
            guard ready == 0,
                  let vertex = try? shaderSource("frame.vert"),
                  let frame = try? shaderSource("frame.frag"),
                  rune_gl_prepare_cutout(handle, vertex, "#define RUNE_INLINE_CUTOUT 1\n" + frame) == 1
            else { return try draw() }
        }
        let records = leaves.map(CutoutRecord.init)
        precondition(MemoryLayout<CutoutRecord>.stride == 128)
        try records.withUnsafeBytes { bytes in
            rune_gl_frame_cutouts(handle, bytes.bindMemory(to: UInt32.self).baseAddress, records.count)
            defer { rune_gl_frame_cutouts(handle, nil, 0) }
            try draw()
        }
    }
}
#endif
