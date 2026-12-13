import Foundation

/// Blend mode supported by the native surface renderer.
public enum SurfaceBlend: UInt8, Sendable, Equatable {
    case sourceOver
    case plusLighter
}

/// Keep the caller's first-use order. A renderer always compiles its primary
/// format even when no secondary targets have been requested.
internal func surfaceExtraFormats<Format: Equatable>(primary: Format, requested: [Format]) -> [Format] {
    var result: [Format] = []
    for format in requested where format != primary && !result.contains(format) {
        result.append(format)
    }
    return result
}

#if canImport(Metal)
@preconcurrency import Metal
import Dispatch
#if canImport(simd)
import simd
#endif

/// GPU surface/video renderer translating `native_surface/video.wgsl` 1:1 to Metal (`rune::native_surface::SurfaceRenderer`).
public final class SurfaceRenderer: @unchecked Sendable {
    var frameDraws: FrameDrawCounters?
    public struct Uniforms: Equatable {
        public var viewport: SIMD4<Float>
        public var node: SIMD4<Float>
        public var image: SIMD4<Float>
        public var radii: SIMD4<Float>
        public var clip: SIMD4<Float>
        public var fade: SIMD4<Float>
        public var fadeOrigin: SIMD4<Float> // (ox, oy, opacity, reserved)
        public var color: SIMD4<Float>      // (format, matrix, transfer, alphaMult)
        public var sampling: SIMD4<Float>   // (oneToOne, srcW, srcH, mirrored)
        public var orient: SIMD4<Float>     // (m00, m01, m10, m11)
        public var clipFade: SIMD4<UInt32>  // packed clip.wgsl fade/round-clip
        // Append to keep the precompiled full-frame shader's uniform layout intact.
        public var crop: SIMD4<Float>       // (x, y, w, h) in coded pixels
    }

    /// The precompiled SDR pipeline keeps its original 192-byte staging ABI.
    /// The extended pipeline appends a single HDR vector for the actual target.
    internal struct ExtendedUniforms {
        var base: Uniforms
        var hdr: SIMD4<Float>
    }

    private struct ImportedFrame {
        let frameId: UInt64
        let hdrPeakNits: Float?
        let handle: (any VideoFrameHandle)?
        let size: (UInt32, UInt32)
        let format: SurfacePixelFormat
        let color: SurfaceColorInfo
        let orient: Orient
        let textures: [MTLTexture] // [plane0, plane1]
        #if canImport(CoreVideo) && canImport(IOSurface)
        let token: RetainedPlaneToken?
        #endif
        let revision: UInt64
        var byteLease: ByteFrameLease?
    }

    private final class PreparedDraw {
        var beforeInstance: UInt32
        var surface: NativeSurface
        var imageFilter: ImageFilter
        var imported: ImportedFrame
        var uniforms: Uniforms
        var uniformBuffer: MTLBuffer?
        var drawn = false
        var isolated = false
        var targetViewport: SIMD4<Float>?

        init(
            beforeInstance: UInt32,
            surface: NativeSurface,
            imageFilter: ImageFilter,
            imported: ImportedFrame,
            uniforms: Uniforms
        ) {
            self.beforeInstance = beforeInstance
            self.surface = surface
            self.imageFilter = imageFilter
            self.imported = imported
            self.uniforms = uniforms
        }
    }

    public let device: MTLDevice
    public let primaryFormat: MTLPixelFormat
    public private(set) var extraFormats: [MTLPixelFormat] = []
    /// Blending space: defaults to `true` (sRGB-encoded) for 8-bit non-sRGB targets (`rgba8Unorm`,
    /// `bgra8Unorm`) and `false` (linear) for `*_srgb` and float targets (`#2129`).
    public var srgbBlend: Bool
    public private(set) var edrHeadroom: Float = 1

    /// Extended dynamic range applies only to floating-point linear targets.
    public func setEDRHeadroom(_ value: Float) {
        edrHeadroom = SurfaceHDR.sanitizeHeadroom(value)
    }

    private var library: MTLLibrary?
    private var extendedLibrary: MTLLibrary?
    private var extendedPipelines: [MTLPixelFormat: [SurfaceBlend: MTLRenderPipelineState]] = [:]
    private let samplerLinear: MTLSamplerState
    private let samplerNearest: MTLSamplerState
    private var pipelinesSourceOver: [MTLPixelFormat: MTLRenderPipelineState] = [:]
    private var pipelinesAdditive: [MTLPixelFormat: MTLRenderPipelineState] = [:]

    #if canImport(CoreVideo) && canImport(IOSurface)
    private var importer: CVPixelBufferImporter?
    #endif

    private var cache: [UInt: (surface: NativeSurface, frame: ImportedFrame)] = [:]
    private var draws: [PreparedDraw] = []
    private var generation: UInt64 = 0
    private var bytePool = ByteSurfacePool<[MTLTexture]>()
    private var directGeneration: [UInt: UInt64] = [:]
    private var pending = PendingSurfaceImports()
    // Plain Metal textures carry their own release guards. Keep the submission
    // wake armed even when the cache replaces the last such image before submit.
    private var pendingReleaseWake = false
    private var activeKeys: Set<UInt> = []
    private var frameSnapshots: [UInt: (frame: NativeSurfaceVideoFrame, mirrored: Bool, revision: UInt64)] = [:]
    private(set) var uniformBufferAllocations = 0

    func collectGpuResources(into usage: inout GpuResourceUsage) {
        var standby = ImportResidency()
        bytePool.includeIdle(in: &standby)
        usage[.nativeSurfaces].add(bytes: standby.allocatedBytes, count: standby.allocations)
        for entry in cache.values {
            let planes = entry.frame.textures
            // Single-plane formats bind one texture to both sampler slots.
            usage.add(planes.first, to: .nativeSurfaces)
            if planes.count > 1, planes[1] !== planes[0] {
                usage.add(planes[1], to: .nativeSurfaces)
            }
        }
        for draw in draws {
            if let buffer = draw.uniformBuffer {
                usage[.uniformBuffers].add(bytes: UInt64(buffer.length))
            }
        }
    }

    /// The worker creates the library, samplers and all requested pipelines. The
    /// completion callback may wake a host without blocking its render loop.
    public final class Building: @unchecked Sendable {
        fileprivate let device: MTLDevice
        fileprivate let format: MTLPixelFormat
        fileprivate let extraFormats: [MTLPixelFormat]
        fileprivate let lock = NSLock()
        fileprivate var result: Result<SurfaceRenderer, any Error>?
        fileprivate let ready = DispatchGroup()

        fileprivate init(device: MTLDevice, format: MTLPixelFormat, extraFormats: [MTLPixelFormat]) {
            self.device = device
            self.format = format
            self.extraFormats = extraFormats
            ready.enter()
        }

        /// A synchronous capture can arrive while a previous live frame
        /// is compiling. It needs the same renderer before drawing.
        func waitForBuild() { ready.wait() }
    }

    public static func build(device: MTLDevice, pixelFormat: MTLPixelFormat = .bgra8Unorm_srgb,
                             extraFormats: [MTLPixelFormat] = [],
                             done: @escaping @Sendable () -> Void) -> Building {
        let building = Building(device: device, format: pixelFormat, extraFormats: extraFormats)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try SurfaceRenderer(device: building.device, pixelFormat: building.format,
                                    extraFormats: building.extraFormats)
            }
            building.lock.withLock { building.result = result }
            building.ready.leave()
            done()
        }
        return building
    }

    /// Take the finished renderer exactly once. Returns nil while work is
    /// pending or after the result has been consumed.
    public static func finish(_ building: Building) throws -> SurfaceRenderer? {
        try building.lock.withLock {
            defer { building.result = nil }
            return try building.result?.get()
        }
    }

    public init(device: MTLDevice, pixelFormat: MTLPixelFormat = .bgra8Unorm_srgb,
                extraFormats: [MTLPixelFormat] = []) throws {
        self.device = device
        self.primaryFormat = pixelFormat
        self.srgbBlend = (pixelFormat == .rgba8Unorm || pixelFormat == .bgra8Unorm)
        let linDesc = MTLSamplerDescriptor()
        linDesc.minFilter = .linear
        linDesc.magFilter = .linear
        linDesc.sAddressMode = .clampToEdge
        linDesc.tAddressMode = .clampToEdge
        guard let lin = device.makeSamplerState(descriptor: linDesc) else {
            throw NativeSurfaceError.importFailed("failed to create linear sampler")
        }
        self.samplerLinear = lin

        let nearDesc = MTLSamplerDescriptor()
        nearDesc.minFilter = .nearest
        nearDesc.magFilter = .nearest
        nearDesc.sAddressMode = .clampToEdge
        nearDesc.tAddressMode = .clampToEdge
        guard let near = device.makeSamplerState(descriptor: nearDesc) else {
            throw NativeSurfaceError.importFailed("failed to create nearest sampler")
        }
        self.samplerNearest = near

        _ = try pipeline(for: pixelFormat, blend: .sourceOver)
        for extra in surfaceExtraFormats(primary: pixelFormat, requested: extraFormats) {
            try ensureFormat(extra)
        }
    }

    var surfaceDamage = NativeSurfaceDamageTracker()
    public var count: Int { draws.count }
    public var isEmpty: Bool { draws.isEmpty }
    public var hasPendingSubmit: Bool { pendingReleaseWake || !pending.isEmpty }
    public var drawsNothing: Bool { draws.isEmpty && !hasPendingSubmit }
    public func setSRGBBlend(_ enabled: Bool) { srgbBlend = enabled }

    public func hasFormat(_ format: MTLPixelFormat) -> Bool { pipelinesSourceOver[format] != nil }

    /// Returns true only if this call compiled a new source-over target.
    @discardableResult
    public func addFormat(_ format: MTLPixelFormat) throws -> Bool {
        guard !hasFormat(format) else { return false }
        try ensureFormat(format)
        return true
    }
    public func addPlusLighter(_ format: MTLPixelFormat) throws { try ensureFormat(format, blend: .plusLighter) }

    internal var hasPreparedSurfaces: Bool { !draws.isEmpty || !activeKeys.isEmpty }

    #if canImport(CoreVideo) && canImport(IOSurface)
    public var livePlanes: Int {
        importer?.livePlanes ?? 0
    }
    #endif

    public func beforeInstance(at index: Int) -> UInt32 {
        draws[index].beforeInstance
    }

    public func ensureFormat(_ pixelFormat: MTLPixelFormat, blend: SurfaceBlend = .sourceOver) throws {
        _ = try pipeline(for: pixelFormat, blend: blend)
    }

    /// Recompiles the `video` Metal shader library and cached format PSOs before swapping atomically.
    public func reload(source: String) throws {
        let newLib = try MetalShaderVersion.makeLibrary(source: source, on: device)
        guard let vs = newLib.makeFunction(name: "video_vs"),
              let fs = newLib.makeFunction(name: "video_fs") else {
            throw NativeSurfaceError.importFailed("missing video_vs / video_fs in reloaded Metal library")
        }
        func makePSO(_ format: MTLPixelFormat, additive: Bool) throws -> MTLRenderPipelineState {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = vs
            desc.fragmentFunction = fs
            let att = desc.colorAttachments[0]!
            att.pixelFormat = format
            att.isBlendingEnabled = true
            att.rgbBlendOperation = .add
            att.alphaBlendOperation = .add
            att.sourceRGBBlendFactor = .one
            att.sourceAlphaBlendFactor = .one
            att.destinationRGBBlendFactor = additive ? .one : .oneMinusSourceAlpha
            att.destinationAlphaBlendFactor = additive ? .one : .oneMinusSourceAlpha
            return try device.makeRenderPipelineState(descriptor: desc)
        }
        var newOver: [MTLPixelFormat: MTLRenderPipelineState] = [:]
        for fmt in pipelinesSourceOver.keys {
            newOver[fmt] = try makePSO(fmt, additive: false)
        }
        var newAdd: [MTLPixelFormat: MTLRenderPipelineState] = [:]
        for fmt in pipelinesAdditive.keys {
            newAdd[fmt] = try makePSO(fmt, additive: true)
        }
        self.library = newLib
        self.pipelinesSourceOver = newOver
        self.pipelinesAdditive = newAdd
    }

    private func pipeline(for pixelFormat: MTLPixelFormat, blend: SurfaceBlend) throws -> MTLRenderPipelineState {
        switch blend {
        case .sourceOver:
            if let existing = pipelinesSourceOver[pixelFormat] { return existing }
            let p = try buildPipeline(pixelFormat: pixelFormat, additive: false)
            pipelinesSourceOver[pixelFormat] = p
            if pixelFormat != primaryFormat { extraFormats.append(pixelFormat) }
            return p
        case .plusLighter:
            if let existing = pipelinesAdditive[pixelFormat] { return existing }
            let p = try buildPipeline(pixelFormat: pixelFormat, additive: true)
            pipelinesAdditive[pixelFormat] = p
            return p
        }
    }

    private func extendedPipeline(for format: MTLPixelFormat, blend: SurfaceBlend) throws -> MTLRenderPipelineState {
        if let existing = extendedPipelines[format]?[blend] { return existing }
        let source = try extendedLibrary ?? MetalShaderVersion.makeLibrary(source: Self.makeMSLSource(cropped: true), on: device)
        extendedLibrary = source
        let pipeline = try buildPipeline(pixelFormat: format, additive: blend == .plusLighter, source: source)
        extendedPipelines[format, default: [:]][blend] = pipeline
        return pipeline
    }

    private func buildPipeline(pixelFormat: MTLPixelFormat, additive: Bool, source: MTLLibrary? = nil) throws -> MTLRenderPipelineState {
        guard let library = source ?? self.library else {
            return try ShaderLibraryCache.makeState(
                named: "video", source: Self.mslSource, requiredFunction: "video_vs", on: device,
                variant: [pixelFormat.rawValue, additive ? 1 : 0]
            ) { candidate, _ in
                try buildPipeline(pixelFormat: pixelFormat, additive: additive, source: candidate)
            }
        }
        guard let vs = library.makeFunction(name: "video_vs"),
              let fs = library.makeFunction(name: "video_fs") else {
            throw NativeSurfaceError.importFailed("missing video_vs / video_fs in Metal library")
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vs
        desc.fragmentFunction = fs
        let att = desc.colorAttachments[0]!
        att.pixelFormat = pixelFormat
        att.isBlendingEnabled = true
        att.rgbBlendOperation = .add
        att.alphaBlendOperation = .add
        att.sourceRGBBlendFactor = .one
        att.sourceAlphaBlendFactor = .one
        if additive {
            att.destinationRGBBlendFactor = .one
            att.destinationAlphaBlendFactor = .one
        } else {
            att.destinationRGBBlendFactor = .oneMinusSourceAlpha
            att.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        return try device.makeRenderPipelineState(descriptor: desc)
    }

    /// Adopt the direct importer's warmed textures and pending submissions.
    /// Both renderers must use the same device.
    public func adoptImporter(_ source: consuming SurfaceImporter) throws {
        let donor = source.renderer
        guard donor.device === device else {
            throw NativeSurfaceError.importFailed("The surface importer belongs to a different Metal device")
        }
        if donor === self { return }
        clear()
        bytePool = donor.bytePool
        donor.bytePool = ByteSurfacePool()
        cache = donor.cache
        pending = donor.pending
        pendingReleaseWake = donor.pendingReleaseWake
        donor.pendingReleaseWake = false
        directGeneration = donor.directGeneration
        generation = donor.generation
        #if canImport(CoreVideo) && canImport(IOSurface)
        importer = donor.importer
        donor.importer = nil
        #endif
        donor.cache = [:]
        donor.pending = PendingSurfaceImports()
        donor.directGeneration = [:]
        donor.generation = 0
    }

    public func residency() -> ImportResidency {
        var total = ImportResidency()
        for image in pending.values { total.include(image, inFlight: true, evictable: false) }
        for (key, item) in cache where pending[item.frame.revision] == nil {
            let old = !activeKeys.contains(key) && directGeneration[key] != generation
            total.include(format: item.frame.format, size: item.frame.size, inFlight: false, evictable: old)
        }
        bytePool.includeIdle(in: &total)
        return total
    }

    public func pruneStale() {
        directGeneration = directGeneration.filter { generation &- $0.value <= 1 }
        for key in cache.keys where !activeKeys.contains(key) && directGeneration[key] == nil {
            cache.removeValue(forKey: key)
        }
        bytePool.retain(Set(cache.keys))
    }

    public func trimUnused() {
        pruneStale()
        bytePool.trimUnused(generation: generation, shown: activeKeys)
    }

    public func clear() {
        surfaceDamage = NativeSurfaceDamageTracker()
        bytePool.clear()
        let retained = (draws, cache, pending)
        draws = []
        activeKeys = []
        directGeneration = [:]
        cache = [:]
        pending = PendingSurfaceImports()
        pendingReleaseWake = false
        withExtendedLifetime(retained) {}
        #if canImport(CoreVideo) && canImport(IOSurface)
        importer?.flush()
        #endif
    }

    public func noteFrameSubmitted() {
        markFrameCommitted()
        generation &+= 1
        pendingReleaseWake = false
        let previous = pending.takeAll()
        withExtendedLifetime(previous) {}
    }

    public func encodeWaits(on commandBuffer: MTLCommandBuffer) {
        for image in pending.values { image.encodeWait(on: commandBuffer) }
    }

    public func submit(_ commandBuffer: MTLCommandBuffer) {
        trackSubmission(commandBuffer: commandBuffer)
        commandBuffer.commit()
    }

    /// Imports (or reuses cached) GPU texture plane(s) for `surface` for external compositors
    /// (`SurfaceRenderer::surface_texture`, `#2568`).
    public func surfaceTexture(for surface: NativeSurface,
                               commandBuffer: MTLCommandBuffer? = nil) throws -> ImportedSurface? {
        pruneStale()
        let key = surface.key
        let latest = surface.renderSnapshot { fence in
            // Direct imports may precede command buffer creation. Their
            // caller encodes the wait through ImportedSurface or the importer.
            guard let commandBuffer else { return fence.canWait(on: self.device) }
            return fence.encodeWait(on: commandBuffer)
        }
        #if canImport(CoreVideo) && canImport(IOSurface)
        if let previous = cache[key]?.frame, previous.revision != latest?.revision, previous.token != nil,
           let tracked = pending[previous.revision], !tracked.hasProducerFence && tracked.handle == nil {
            // Plain Metal submissions retain the plane release guards. Keep
            // explicit producer waits and frame handles even when the same
            // surface is imported again before encodeWaits and submission.
            _ = pending.remove(previous.revision)
        }
        #endif
        guard let snapshot = latest else {
            directGeneration.removeValue(forKey: key)
            cache.removeValue(forKey: key)
            bytePool.remove(surface: key)
            return nil
        }
        let imported: ImportedFrame
        if let cached = cache[key]?.frame, cached.revision == snapshot.revision {
            imported = cached
        } else {
            do {
                imported = try importFrame(snapshot.frame, key: key, revision: snapshot.revision)
                cache[key] = (surface, imported)
                surface.setLastError(nil)
            } catch {
                surface.setLastError("\(error)")
                cache.removeValue(forKey: key)
                throw error
            }
        }
        // Raw Metal handles can be retained independently of ImportedSurface.
        bytePool.markExported(surface: key, revision: imported.revision)
        var result = ImportedSurface(
            textures: imported.textures,
            frameId: imported.frameId,
            revision: imported.revision,
            size: imported.size,
            format: imported.format,
            color: imported.color,
            orient: imported.orient,
            mirrored: snapshot.mirrored
        )
        #if canImport(CoreVideo) && canImport(IOSurface)
        result.retainedPlanes = imported.token
        #endif
        result.handle = imported.handle
        result.capturedFrame = snapshot.frame
        result.hdrPeakNits = imported.hdrPeakNits
        directGeneration[key] = generation
        if let commandBuffer {
            result.retainUntilCompleted(commandBuffer)
        } else {
            var hold = result.handle != nil || result.hasProducerFence
            #if canImport(CoreVideo) && canImport(IOSurface)
            if result.retainedPlanes?.hasRelease == true {
                pendingReleaseWake = true
                hold = true
            }
            #endif
            if hold { _ = pending.record(result) }
        }
        return result
    }

    public func surfaceExternalTexture(for surface: NativeSurface,
                                       options: ExternalTextureOptions = .init(),
                                       commandBuffer: MTLCommandBuffer? = nil) throws -> ExternalSurface? {
        try surfaceTexture(for: surface, commandBuffer: commandBuffer)?.externalTexture(options: options)
    }

    /// Latches the current picture for each surface draw and prepares GPU textures and uniforms.
    /// Empty draw lists release placements while keeping recent direct imports.
    @discardableResult
    public func prepare(draws inputDraws: [SurfaceDraw], viewport: (UInt32, UInt32),
                        commandBuffer: MTLCommandBuffer? = nil) -> Result<Void, MetalTextureSizeError> {
        activeKeys.removeAll(keepingCapacity: true)
        var count = 0
        var tracked: [TrackedSurfaceDraw] = []
        tracked.reserveCapacity(inputDraws.count)
        defer { frameSnapshots.removeAll(keepingCapacity: true) }

        for d in inputDraws {
            guard d.rect.z > 0 && d.rect.w > 0 else { continue }
            activeKeys.insert(d.surface.key)
            let cacheKey = d.surface.key
            let snapshot = frameSnapshots[cacheKey] ?? d.surface.renderSnapshot { fence in
                guard let commandBuffer else { return false }
                return fence.encodeWait(on: commandBuffer)
            }
            guard let snapshot else {
                cache.removeValue(forKey: cacheKey)
                continue
            }

            frameSnapshots[cacheKey] = snapshot
            let imported: ImportedFrame
            if let cached = cache[cacheKey]?.frame, cached.revision == snapshot.revision {
                imported = cached
            } else {
                do {
                    imported = try importFrame(snapshot.frame, key: cacheKey, revision: snapshot.revision)
                    cache[cacheKey] = (d.surface, imported)
                    d.surface.setLastError(nil)
                } catch {
                    d.surface.setLastError("\(error)")
                    cache.removeValue(forKey: cacheKey)
                    if let sizeError = error as? MetalTextureSizeError {
                        draws.removeAll(keepingCapacity: true)
                        return .failure(sizeError)
                    }
                    continue
                }
            }

            tracked.append(TrackedSurfaceDraw(d, frame: snapshot.frame, revision: snapshot.revision,
                                              mirrored: snapshot.mirrored, punch: false, viewport: viewport))
            let (imageRect, exact) = d.imageGeometry(frame: snapshot.frame)
            let filter = d.surface.imageFilter

            let fmtCode: Float
            switch imported.format {
            case .bgra, .rgba, .rgba16Float: fmtCode = 0.0
            case .nv12Video: fmtCode = 1.0
            case .nv12Full: fmtCode = 2.0
            case .p010Video: fmtCode = 3.0
            case .p010Full: fmtCode = 4.0
            }
            // Under Nearest, zero source dimensions keep the shader's tap count at 1x1 (`#2826`).
            let crop = snapshot.frame.crop.pixelRect
            let sampleW: Float = filter == .nearest ? 0.0 : crop.z
            let sampleH: Float = filter == .nearest ? 0.0 : crop.w

            var uniforms = Uniforms(
                viewport: SIMD4<Float>(Float(viewport.0), Float(viewport.1), 0, 0),
                node: d.rect,
                image: imageRect,
                radii: d.radii,
                clip: d.clip,
                fade: d.fade,
                fadeOrigin: SIMD4<Float>(d.fadeOrigin.x, d.fadeOrigin.y, abs(d.opacity), 0),
                color: d.colorUniform(formatCode: fmtCode, color: imported.color, srgbBlend: srgbBlend),
                sampling: SIMD4<Float>(exact ? 1.0 : 0.0, sampleW, sampleH, snapshot.mirrored ? 1.0 : 0.0),
                orient: SIMD4<Float>(imported.orient.m00, imported.orient.m01, imported.orient.m10, imported.orient.m11),
                clipFade: d.clipFade,
                crop: crop
            )

            if count < draws.count {
                let slot = draws[count]
                if slot.uniforms != uniforms {
                    // The previous buffer may still be in flight. Moving draws use Metal's
                    // inline copy, so a later prepare cannot overwrite earlier commands.
                    slot.uniformBuffer = nil
                    slot.uniforms = uniforms
                } else if slot.uniformBuffer == nil {
                    // Once geometry settles, even a new video frame can retain this binding.
                    slot.uniformBuffer = device.makeBuffer(bytes: &uniforms, length: MemoryLayout<Uniforms>.stride,
                                                           options: .storageModeShared)
                    if slot.uniformBuffer != nil { uniformBufferAllocations += 1 }
                }
                slot.surface = d.surface
                slot.imageFilter = filter
                slot.imported = imported
                slot.beforeInstance = d.beforeInstance
                slot.drawn = false
                slot.isolated = false
                slot.targetViewport = nil
            } else {
                draws.append(PreparedDraw(beforeInstance: d.beforeInstance, surface: d.surface,
                                          imageFilter: filter, imported: imported, uniforms: uniforms))
            }
            count += 1
        }

        if count < draws.count { draws.removeLast(draws.count - count) }
        surfaceDamage.update(tracked, srgb: srgbBlend, headroom: edrHeadroom, viewport: viewport)
        pruneStale()
        return .success(())
    }

    public func target(index: Int, bounds: SIMD4<Float>) {
        guard draws.indices.contains(index) else { return }
        draws[index].targetViewport = SIMD4(bounds.z, bounds.w, bounds.x, bounds.y)
    }

    public func drawMain(encoder: MTLRenderCommandEncoder, index: Int, pixelFormat: MTLPixelFormat? = nil,
                         blend: SurfaceBlend = .sourceOver) {
        draw(encoder: encoder, index: index, pixelFormat: pixelFormat, blend: blend)
    }

    public func drawIsolated(encoder: MTLRenderCommandEncoder, index: Int, pixelFormat: MTLPixelFormat? = nil,
                             blend: SurfaceBlend = .sourceOver) {
        guard draws.indices.contains(index) else { return }
        draws[index].isolated = true
        draw(encoder: encoder, index: index, pixelFormat: pixelFormat, blend: blend)
    }

    public func drewIsolated(_ key: UInt) -> Bool? {
        draws.first { $0.surface.key == key }?.isolated
    }

    /// Encodes surface draw `index` into an already-open Metal render command encoder.
    /// When `targetViewport` is supplied (`(targetW, targetH, originX, originY)`), draws are
    /// reprojected into an isolated layer target without shifting frame-space UVs or clips.
    public func draw(
        encoder: MTLRenderCommandEncoder,
        index: Int,
        pixelFormat: MTLPixelFormat? = nil,
        blend: SurfaceBlend = .sourceOver,
        targetViewport: SIMD4<Float>? = nil
    ) {
        guard index >= 0 && index < draws.count else { return }
        let p = draws[index]
        if targetViewport != nil { p.isolated = true }
        let targetViewport = targetViewport ?? p.targetViewport
        let fmt = pixelFormat ?? primaryFormat
        let clip = p.uniforms.clip
        guard clip.z > clip.x, clip.w > clip.y else { return }
        let pipe: MTLRenderPipelineState
        let extended = p.imported.handle?.display.isCropped == true
            || p.uniforms.color.x >= 3 || p.uniforms.color.y >= 2 || p.uniforms.color.z >= 4
        do {
            if extended {
                pipe = try extendedPipeline(for: fmt, blend: blend)
            } else {
                pipe = try pipeline(for: fmt, blend: blend)
            }
        } catch {
            p.surface.setLastError(String(describing: error))
            return
        }
        encoder.setRenderPipelineState(pipe)
        if extended {
            var u = p.uniforms
            if let targetViewport { u.viewport = targetViewport }
            let floatTarget = fmt == .rgba16Float || fmt == .rgba32Float || fmt.compactWideColor == .bgr10XrSrgb
            let hdr = SurfaceHDR.uniform(transfer: p.imported.color.transfer, peakNits: p.imported.hdrPeakNits,
                                         headroom: !srgbBlend && floatTarget ? edrHeadroom : 1)
            var values = ExtendedUniforms(base: u, hdr: hdr)
            encoder.setVertexBytes(&values, length: MemoryLayout<ExtendedUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&values, length: MemoryLayout<ExtendedUniforms>.stride, index: 0)
        } else if targetViewport == nil, let buffer = p.uniformBuffer {
            encoder.setVertexBuffer(buffer, offset: 0, index: 0)
            encoder.setFragmentBuffer(buffer, offset: 0, index: 0)
        } else {
            var u = p.uniforms
            if let targetViewport { u.viewport = targetViewport }
            encoder.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        }
        encoder.setFragmentTexture(p.imported.textures[0], index: 0)
        encoder.setFragmentTexture(p.imported.textures[1], index: 1)
        encoder.setFragmentSamplerState(p.imageFilter == .nearest ? samplerNearest : samplerLinear, index: 0)
        encoder.setFragmentSamplerState(samplerNearest, index: 1)
        frameDraws?.addDraws()
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        p.drawn = true
    }

    /// Attaches retention tokens and submission/completion timing reporters to `commandBuffer`,
    /// mirroring `SurfaceRenderer::submit` so observers fire with `submittedAt`, `completedAt`,
    /// and GPU start/end timestamps, while imported planes remain alive until GPU completion.
    public func trackSubmission(commandBuffer: MTLCommandBuffer) {
        for image in pending.values { image.retainUntilCompleted(commandBuffer) }
        noteFrameSubmitted()
        let drawnDraws = draws.filter { $0.drawn }
        for draw in drawnDraws { draw.drawn = false }
        guard !drawnDraws.isEmpty else { return }

        let submittedAt = ContinuousClock.now
        var heldTextures: [MTLTexture] = []
        #if canImport(CoreVideo) && canImport(IOSurface)
        var heldTokens: [RetainedPlaneToken] = []
        #endif
        var reporters: [(NativeSurface, FrameTiming)] = []

        for p in drawnDraws {
            heldTextures.append(contentsOf: p.imported.textures)
            #if canImport(CoreVideo) && canImport(IOSurface)
            if let tok = p.imported.token {
                heldTokens.append(tok)
            }
            #endif
            let timing = FrameTiming(frameId: p.imported.frameId, submittedAt: submittedAt)
            reporters.append((p.surface, timing))
        }

        // Notify initial submission before installing completion handler.
        for (surface, timing) in reporters {
            surface.report(timing)
        }

        #if canImport(CoreVideo) && canImport(IOSurface)
        let capturedTokens = heldTokens
        #endif
        let capturedFrames = drawnDraws.compactMap { $0.imported.handle }
        let capturedLeases = drawnDraws.compactMap { $0.imported.byteLease }
        let capturedTextures = heldTextures
        let immutableReporters = reporters
        commandBuffer.addCompletedHandler { cb in
            withExtendedLifetime(capturedTextures) {}
            withExtendedLifetime(capturedFrames) {}
            withExtendedLifetime(capturedLeases) {}
            #if canImport(CoreVideo) && canImport(IOSurface)
            withExtendedLifetime(capturedTokens) {}
            #endif
            guard cb.status == .completed else { return }
            let completedAt = ContinuousClock.now
            let (start, end) = (cb.gpuStartTime, cb.gpuEndTime)
            let valid = start.isFinite && start >= 0 && end.isFinite && end > 0 && end >= start
            for (surface, var timing) in immutableReporters {
                timing.completedAt = completedAt
                timing.gpuStartSeconds = valid ? start : nil
                timing.gpuEndSeconds = valid ? end : nil
                surface.report(timing)
            }
        }
    }

    private func importFrame(_ frame: NativeSurfaceVideoFrame, key: UInt, revision: UInt64) throws -> ImportedFrame {
        if case .bytes = frame.source {} else { bytePool.remove(surface: key) }
        switch frame.source {
        case .dmabuf, .bytes:
            let planes = try frame.bytePlanes()
            let bf = frame
            let tex0Fmt: MTLPixelFormat
            switch bf.format {
            case .bgra: tex0Fmt = .bgra8Unorm
            case .rgba: tex0Fmt = .rgba8Unorm
            case .nv12Video, .nv12Full: tex0Fmt = .r8Unorm
            case .p010Video, .p010Full: tex0Fmt = .r16Unorm
            case .rgba16Float: tex0Fmt = .rgba16Float
            }
            let bpr0 = Int(bf.size.0) * bf.format.rowBytesPerPixel
            func write(_ existing: [MTLTexture]?, _ dirty: [SIMD4<UInt32>]?) throws -> [MTLTexture] {
                let tex0 = try uploadTexture(width: Int(bf.size.0), height: Int(bf.size.1), pixelFormat: tex0Fmt,
                                             bytesPerRow: bpr0, data: planes[0], previous: existing?[0], dirty: dirty)
                if !bf.format.isBiplanar { return [tex0, tex0] }
                let tex1 = try uploadTexture(width: Int(bf.size.0) / 2, height: Int(bf.size.1) / 2,
                                             pixelFormat: bf.format.isP010 ? .rg16Unorm : .rg8Unorm,
                                             bytesPerRow: bpr0, data: planes[1], previous: existing?[1],
                                             dirty: dirty, planeShift: 1)
                return [tex0, tex1]
            }
            let textures: [MTLTexture]
            var lease: ByteFrameLease?
            if case .bytes = frame.source {
                let uploaded = try bytePool.upload(surface: key, frame: frame, revision: revision,
                                                   generation: generation, writer: write)
                lease = uploaded.lease
                textures = uploaded.storage
            } else {
                textures = try write(nil, nil)
            }
            #if canImport(CoreVideo) && canImport(IOSurface)
            return ImportedFrame(frameId: frame.id, hdrPeakNits: frame.hdrPeakNits, handle: frame.handle,
                                 size: frame.size, format: frame.format, color: frame.color, orient: frame.orient,
                                 textures: textures, token: nil, revision: revision, byteLease: lease)
            #else
            return ImportedFrame(frameId: frame.id, hdrPeakNits: frame.hdrPeakNits, handle: frame.handle,
                                 size: frame.size, format: frame.format, color: frame.color, orient: frame.orient,
                                 textures: textures, revision: revision, byteLease: lease)
            #endif
        #if canImport(CoreVideo) && canImport(IOSurface)
        case .pixelBuffer(let pb):
            if importer == nil {
                importer = try CVPixelBufferImporter(device: device)
            }
            let (textures, token) = try autoreleasepool {
                try importer!.import(pb, format: frame.format, size: frame.size)
            }
            return ImportedFrame(
                frameId: frame.id,
                hdrPeakNits: frame.hdrPeakNits,
                handle: frame.handle,
                size: frame.size,
                format: frame.format,
                color: frame.color,
                orient: frame.orient,
                textures: textures,
                token: token,
                revision: revision
            )
        #endif
        }
    }

    private func uploadTexture(width: Int, height: Int, pixelFormat: MTLPixelFormat,
                               bytesPerRow: Int, data: Data, previous: MTLTexture?,
                               dirty: [SIMD4<UInt32>]?, planeShift: Int = 0) throws -> MTLTexture {
        let tex: MTLTexture
        if let previous {
            tex = previous
        } else {
            try MetalTextureLimits.validate(width: width, height: height, resource: "surface plane", on: device)
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: pixelFormat, width: width, height: height, mipmapped: false)
            desc.usage = [.shaderRead]
            desc.storageMode = .shared
            guard let texture = device.makeTexture(descriptor: desc) else {
                throw NativeSurfaceError.importFailed("makeTexture \(width)x\(height) failed")
            }
            tex = texture
        }
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            if let dirty, previous != nil {
                let stride = bytesPerRow / width
                for rect in dirty {
                    let x = Int(rect.x) >> planeShift
                    let y = Int(rect.y) >> planeShift
                    let region = MTLRegionMake2D(x, y, Int(rect.z) >> planeShift, Int(rect.w) >> planeShift)
                    tex.replace(region: region, mipmapLevel: 0,
                                withBytes: base.advanced(by: y * bytesPerRow + x * stride), bytesPerRow: bytesPerRow)
                }
            } else {
                tex.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                            withBytes: base, bytesPerRow: bytesPerRow)
            }
        }
        return tex
    }

    // MARK: - Self-contained 1:1 translation of `crates/rune-media/src/native_surface/video.wgsl`

    // Keep the bundled library for ordinary full-frame SDR video. Compile the
    // extended source lazily for a crop, wide gamut, linear or HDR transfer, P010 or inversion.
    private static let extendedColorMSL = """
    static inline float3 bt709Decode(float3 x) {
        return select(pow((x + 0.099f) / 1.099f, float3(1.0f / 0.45f)), x / 4.5f, x < float3(0.081f));
    }

    static inline float3 srgbEncode(float3 x) {
        float3 v = clamp(x, float3(0.0f), float3(1.0f));
        return select(1.055f * pow(max(v, float3(0.0031308f)), float3(1.0f / 2.4f)) - 0.055f,
                   v * 12.92f, v <= float3(0.0031308f));
    }

    // SMPTE ST 2084, with 203 cd/m² reference white.
    static inline float pqToEDR(float value) {
        if (value <= 0.0f) return 0.0f;
        if (value >= 1.0f) return 10000.0f / 203.0f;
        float p = pow(value, 1.0f / 78.84375f);
        float n = max(p - 0.8359375f, 0.0f);
        float d = max(18.8515625f - 18.6875f * p, 1e-30f);
        return n > 0.0f ? pow(n / d, 1.0f / 0.1593017578125f) * (10000.0f / 203.0f) : 0.0f;
    }

    static inline float edrToPQ(float value) {
        if (value <= 0.0f) return 0.0f;
        if (value >= 10000.0f / 203.0f) return 1.0f;
        float p = pow(value * (203.0f / 10000.0f), 0.1593017578125f);
        return pow((0.8359375f + 18.8515625f * p) / (1.0f + 18.6875f * p), 78.84375f);
    }

    static inline float3 hlgToEDR(float3 x, int flags) {
        float3 lo = (x * x) / 3.0f;
        float3 hi = (exp((x - 0.55991073f) / 0.17883277f) + 0.28466892f) / 12.0f;
        float3 scene = select(hi, lo, x <= float3(0.5f));
        float3 weights = float3(0.2126f, 0.7152f, 0.0722f);
        if ((flags & 8) != 0) weights = float3(0.2627f, 0.6780f, 0.0593f);
        else if ((flags & 2) != 0) weights = float3(0.22897456f, 0.69173852f, 0.07928691f);
        float luma = dot(weights, scene);
        return luma > 0.0f ? scene * (pow(luma, 0.2f) * 4.922419f) : float3(0.0f);
    }

    // BT.2390 section 5.4f.1. Compress the source-gamut peak with one shared RGB scale.
    static inline float3 toneMapBT2390(float3 rgb, float4 hdr) {
        float peak = max(rgb.r, max(rgb.g, rgb.b));
        if (peak <= 0.0f) return float3(0.0f);
        float mapped = min(peak, hdr.y);
        if (hdr.x > hdr.y && hdr.z > 0.0f) {
            float value = min(edrToPQ(peak) / hdr.z, 1.0f);
            float target = hdr.w / hdr.z;
            float knee = max(1.5f * target - 0.5f, 0.0f);
            if (value > knee && knee < 1.0f) {
                float t = (value - knee) / (1.0f - knee);
                float t2 = t * t, t3 = t2 * t;
                value = (2.0f * t3 - 3.0f * t2 + 1.0f) * knee + (t3 - 2.0f * t2 + t) * (1.0f - knee)
                      + (3.0f * t2 - 2.0f * t3) * target;
            }
            mapped = min(pqToEDR(value * hdr.z), hdr.y);
        }
        return rgb * (mapped / peak);
    }

    static inline float3 toSRGBPrimaries(float3 c, int flags) {
        if ((flags & 8) != 0) return float3(
            1.660491f * c.r - 0.5876411f * c.g - 0.07284986f * c.b,
            -0.12455048f * c.r + 1.1328999f * c.g - 0.008349422f * c.b,
            -0.018150764f * c.r - 0.1005789f * c.g + 1.1187297f * c.b);
        if ((flags & 2) != 0) return float3(
            1.2249402f * c.r - 0.22494018f * c.g,
            -0.042056955f * c.r + 1.042057f * c.g,
            -0.019637555f * c.r - 0.07863605f * c.g + 1.0982736f * c.b);
        return c;
    }

    static inline float3 workingRGB(float3 rgb, int flags, int mode, float4 hdr) {
        float3 x = clamp(rgb, float3(0.0f), float3(1.0f));
        if (mode == 2 && (flags & 10) == 0) return x;
        float3 lin;
        if (mode == 4 || mode == 5) lin = rgb;
        else if (mode == 6 || mode == 7)
            lin = toneMapBT2390(float3(pqToEDR(x.r), pqToEDR(x.g), pqToEDR(x.b)), hdr);
        else if (mode == 8 || mode == 9) lin = toneMapBT2390(hlgToEDR(x, flags), hdr);
        else if (mode == 0 || mode == 2)
            lin = select(pow((x + 0.055f) / 1.055f, float3(2.4f)), x / 12.92f, x <= float3(0.04045f));
        else lin = bt709Decode(x);
        lin = toSRGBPrimaries(lin, flags);
        if (mode == 2 || mode == 3 || mode == 5 || mode == 7 || mode == 9) return srgbEncode(lin);
        return lin;
    }

    static inline float3 ycbcrRGB(float y, float2 cbcr, int flags) {
        float kr = 0.299f, kb = 0.114f;
        if ((flags & 4) != 0) { kr = 0.2627f; kb = 0.0593f; }
        else if ((flags & 1) != 0) { kr = 0.2126f; kb = 0.0722f; }
        float r = y + 2.0f * (1.0f - kr) * cbcr.y;
        float b = y + 2.0f * (1.0f - kb) * cbcr.x;
        float g = (y - kr * r - kb * b) / (1.0f - kr - kb);
        return float3(r, g, b);
    }


    static inline float4 convert_video_sample(float4 a, float2 uv, constant VideoUniforms &u) {
        int fmt = int(u.color.x + 0.5f);
        int flags = int(u.color.y + 0.5f);
        float3 rgb = a.rgb;
        float alpha = a.a;
        if (fmt != 0) {
            float y = a.r;
            float2 c = uv - 128.0f / 255.0f;
            if (fmt == 1) {
                y = (y - 16.0f / 255.0f) * (255.0f / 219.0f);
                c *= 255.0f / 224.0f;
            } else if (fmt == 3 || fmt == 4) {
                y = fmt == 3 ? (y * 65535.0f - 4096.0f) / 56064.0f : y * (65535.0f / 65472.0f);
                c = (uv * 65535.0f - 32768.0f) / (fmt == 3 ? 57344.0f : 65472.0f);
            }
            rgb = ycbcrRGB(y, c, flags);
            alpha = 1.0f;
        }
        return float4(workingRGB(rgb, flags, int(u.color.z + 0.5f), u.hdr) * alpha, alpha);
    }
    """

    internal static let mslSource = makeMSLSource(cropped: false)

    internal static func makeMSLSource(cropped: Bool) -> String {
        let exactRead = cropped ? """
            int2 texelCoord = int2(u.crop.xy) + clamp(int2(floor(buffer)), int2(0), int2(u.crop.zw) - 1);
        """ : """
            int2 maxTex = int2(int(plane0.get_width()), int(plane0.get_height())) - 1;
                int2 texelCoord = clamp(int2(floor(buffer)), int2(0), max(maxTex, int2(0)));
        """
        let filteredRead = cropped ? """
                    float2 coded = float2(plane0.get_width(), plane0.get_height());
                        float2 pos = clamp((uv + offset) * u.crop.zw, float2(0.5f), u.crop.zw - 0.5f);
                        float2 coord = (u.crop.xy + pos) / coded;
                        texel += sample_linear_video(coord, u, plane0, plane1, filtering);
        """ : """
                    texel += sample_linear_video(uv + offset, u, plane0, plane1, filtering);
        """
        let inversion = cropped ? """
        if ((int(u.color.y + 0.5f) & 64) != 0) {
            int mode = int(u.color.z + 0.5f);
            if (mode == 2 || mode == 3 || mode == 5 || mode == 7 || mode == 9) {
                texel.rgb = max(float3(texel.a) - texel.rgb, float3(0.0f));
            } else if (texel.a > 0.0f) {
                float3 inverse = 1.0f - srgbEncode(texel.rgb / texel.a);
                texel.rgb = texel.a * select(pow((inverse + 0.055f) / 1.055f, float3(2.4f)),
                                             inverse / 12.92f, inverse <= float3(0.04045f));
            }
        }

        """ : ""
        let conversion = cropped ? extendedColorMSL : """
    static inline float3 bt709_decode(float3 x) {
        return select(pow((x + 0.099f) / 1.099f, float3(1.0f / 0.45f)), x / 4.5f, x < float3(0.081f));
    }

    static inline float3 srgb_encode(float3 x) {
        float3 v = clamp(x, float3(0.0f), float3(1.0f));
        return select(1.055f * pow(max(v, float3(0.0031308f)), float3(1.0f / 2.4f)) - 0.055f, v * 12.92f, v <= float3(0.0031308f));
    }

    static inline float3 apply_transfer(float3 c, float mode) {
        float3 x = clamp(c, float3(0.0f), float3(1.0f));
        if (mode > 2.5f) return srgb_encode(bt709_decode(x));
        if (mode > 1.5f) return x;
        if (mode < 0.5f) {
            return select(pow((x + 0.055f) / 1.055f, float3(2.4f)), x / 12.92f, x <= float3(0.04045f));
        }
        return bt709_decode(x);
    }

    static inline float3 yuv_to_rgb(float y, float cb, float cr, float matrix) {
        if (matrix > 0.5f) {
            // BT.709
            return float3(
                y + 1.5748f * cr,
                y - 0.187324f * cb - 0.468124f * cr,
                y + 1.8556f * cb
            );
        }
        // BT.601
        return float3(
            y + 1.402f * cr,
            y - 0.344136f * cb - 0.714136f * cr,
            y + 1.772f * cb
        );
    }

    static inline float4 convert_video_sample(
        float4 a,
        float2 uvRaw,
        constant VideoUniforms &u
    ) {
        float fmt = u.color.x;
        float3 rgb;
        float alpha = 1.0f;
        if (fmt < 0.5f) {
            rgb = a.rgb;
            alpha = a.a;
        } else {
            float y = a.r;
            float2 c = uvRaw - float2(128.0f / 255.0f);
            if (fmt < 1.5f) {
                y = (y - (16.0f / 255.0f)) * (255.0f / 219.0f);
                c *= (255.0f / 224.0f);
            }
            rgb = clamp(yuv_to_rgb(y, c.x, c.y, u.color.y), 0.0f, 1.0f);
        }
        float3 lin = apply_transfer(rgb, u.color.z);
        return float4(lin * alpha, alpha);
    }
    """
        return """
    #include <metal_stdlib>
    using namespace metal;

    struct VideoUniforms {
        float4 viewport;
        float4 node;
        float4 image;
        float4 radii;
        float4 clip;
        float4 fade;
        float4 fadeOrigin; // (ox, oy, opacity, reserved)
        float4 color;      // (format, matrix, transfer, opacity)
        float4 sampling;   // (oneToOne, srcW, srcH, mirrored)
        float4 orient;     // (m00, m01, m10, m11)
        uint4 clipFade;\(cropped ? "\n    float4 crop;\n    float4 hdr;" : "")
    };

    struct VideoOut {
        float4 pos [[position]];
    };

    vertex VideoOut video_vs(
        uint vid [[vertex_id]],
        constant VideoUniforms &u [[buffer(0)]]
    ) {
        float2 corner = float2(float(vid & 1u), float((vid >> 1u) & 1u));
        float2 px = u.node.xy + corner * u.node.zw;
        float2 local = px - u.viewport.zw;
        float2 ndc = float2(
            (local.x / max(1.0f, u.viewport.x)) * 2.0f - 1.0f,
            1.0f - (local.y / max(1.0f, u.viewport.y)) * 2.0f
        );
        VideoOut out;
        out.pos = float4(ndc, 0.0f, 1.0f);
        return out;
    }

    static inline float sd_continuous_video(float2 p, float2 halfSize, float r) {
        float e = 1.52866483f * r;
        float2 q = halfSize - abs(p);
        float2 v = float2(e) - q;
        if (v.x <= 0.0f || v.y <= 0.0f) { return max(-q.x, -q.y); }
        float u = atan2(v.y, v.x) * (4.0f / 3.14159265f) - 1.0f;
        float u2 = u * u;
        return length(v) - e * (1.14602295f + u2 * (-0.37573161f + u2 * (0.30796609f - 0.07724354f * u2)));
    }

    static inline float sd_rounded_box(float2 p, float2 halfSize, float4 r) {
        float rr = (p.x > 0.0f) ? ((p.y > 0.0f) ? r.z : r.y) : ((p.y > 0.0f) ? r.w : r.x);
        float cr = min(max(0.0f, abs(rr)), min(halfSize.x, halfSize.y));
        if (rr < 0.0f) {
            return sd_continuous_video(p, halfSize, cr);
        }
        float2 q = abs(p) - halfSize + cr;
        return length(max(q, float2(0.0f))) + min(max(q.x, q.y), 0.0f) - cr;
    }

    static inline float4 unpack_clip_radii_video(uint w) {
        if (w == 0u) { return float4(0.0f); }
        if ((w & 0x60000000u) != 0x60000000u) {
            return float4(as_type<float>(w));
        }
        float step = ((w & 0x10000000u) != 0u) ? 2.0f : 0.5f;
        float sgn = ((w & 0x80000000u) != 0u) ? -1.0f : 1.0f;
        return float4(
            float(w & 0x7Fu),
            float((w >> 7u) & 0x7Fu),
            float((w >> 14u) & 0x7Fu),
            float((w >> 21u) & 0x7Fu)
        ) * (step * sgn);
    }

    // Pure-u32 IEEE-754 half-float decode (`video.wgsl` `unpack_f16`/`unpack_f16x2`, `#1564`, `#1778`).
    static inline float unpack_f16_video(uint h) {
        uint sign = (h & 0x8000u) << 16u;
        uint exp = (h >> 10u) & 0x1Fu;
        uint mant = h & 0x03FFu;
        uint sub = sign | as_type<uint>(float(mant) * (1.0f / 16777216.0f));
        uint norm = sign | ((exp + 112u) << 23u) | (mant << 13u);
        uint inf_nan = sign | 0x7F800000u | (mant << 13u) | (mant != 0u ? 0x00400000u : 0u);
        uint bits = (exp == 0u) ? sub : ((exp == 31u) ? inf_nan : norm);
        return as_type<float>(bits);
    }

    static inline float2 unpack_f16x2_video(uint packed) {
        return float2(unpack_f16_video(packed & 0xFFFFu), unpack_f16_video(packed >> 16u));
    }

    static inline float ramp_video(float d, float width) {
        if (width == 0.0f) { return clamp(d + 0.5f, 0.0f, 1.0f); }
        float x = clamp(d / abs(width), 0.0f, 1.0f);
        if (width < 0.0f) { return x; }
        return x * x * (3.0f - 2.0f * x);
    }

    static inline float clip_alpha_video(float2 p, float4 clipRect, uint4 clipFade) {
        float4 hard = float4(p - clipRect.xy, clipRect.zw - p);
        float4 fade = float4(0.0f);
        if ((clipFade.x | clipFade.y) != 0u) {
            fade = float4(unpack_f16x2_video(clipFade.x), unpack_f16x2_video(clipFade.y));
        }
        float clip = 1.0f;
        if (clipFade.z == 0u) {
            clip = ramp_video(hard.x, fade.x)
                 * ramp_video(hard.y, fade.y)
                 * ramp_video(hard.z, fade.z)
                 * ramp_video(hard.w, fade.w);
        } else {
            for (uint edge = 0u; edge < 4u; ++edge) {
                uint raw_off = (clipFade.z >> (edge * 8u)) & 0xFFu;
                bool is_stops = (raw_off & 0x80u) != 0u;
                uint off_u = raw_off & 0x7Fu;
                // Native surfaces carry no stop table; degrade stop-tagged edges to linear ramp (`#1329`).
                float fw = is_stops ? -abs(fade[edge]) : fade[edge];
                float a;
                if (off_u >= 127u) {
                    a = ramp_video(hard[edge], 0.0f);
                } else if (off_u > 0u) {
                    float offset = float(off_u) * (1.0f / 127.0f);
                    a = min(ramp_video(hard[edge], 0.0f), ramp_video(hard[edge] + offset * abs(fw), fw));
                } else {
                    a = ramp_video(hard[edge], fw);
                }
                clip *= a;
            }
        }
        if (clipFade.w != 0u) {
            float2 h = (clipRect.zw - clipRect.xy) * 0.5f;
            float mask = clamp(0.5f - sd_rounded_box(p - clipRect.xy - h, h, unpack_clip_radii_video(clipFade.w)), 0.0f, 1.0f);
            clip *= mask;
        }
        return clip;
    }

    \(conversion)

    static inline float4 sample_linear_video(
        float2 uv,
        constant VideoUniforms &u,
        texture2d<float> plane0,
        texture2d<float> plane1,
        sampler filtering
    ) {
        float4 p0 = plane0.sample(filtering, uv, level(0.0f));
        float2 p1 = (u.color.x >= 0.5f) ? plane1.sample(filtering, uv, level(0.0f)).rg : float2(0.5f);
        return convert_video_sample(p0, p1, u);
    }

    fragment float4 video_fs(
        VideoOut in [[stage_in]],
        constant VideoUniforms &u [[buffer(0)]],
        texture2d<float> plane0 [[texture(0)]],
        texture2d<float> plane1 [[texture(1)]],
        sampler filtering [[sampler(0)]],
        sampler sampNearest [[sampler(1)]]
    ) {
        (void)sampNearest;
        float2 frag = in.pos.xy + u.viewport.zw;
        float2 local = frag - u.image.xy;
        float2 unflipped = local / max(u.image.zw, float2(1.0f));
        if (unflipped.x < 0.0f || unflipped.x >= 1.0f || unflipped.y < 0.0f || unflipped.y >= 1.0f) {
            discard_fragment();
        }
        if (u.sampling.w > 0.5f) {
            local.x = u.image.z - local.x;
        }
        float2 col0 = float2(u.orient.x, u.orient.z);
        float2 col1 = float2(u.orient.y, u.orient.w);
        float2 size = abs(col0) * u.image.z + abs(col1) * u.image.w;
        float2 d = local - u.image.zw * 0.5f;
        float2 buffer = float2(u.orient.x * d.x + u.orient.y * d.y, u.orient.z * d.x + u.orient.w * d.y) + size * 0.5f;
        float2 uv = buffer / max(size, float2(1.0f));

        float4 texel;
        if (u.sampling.x > 0.5f) {
        \(exactRead)
            float4 p0 = plane0.read(uint2(texelCoord), 0);
            float2 p1 = (u.color.x >= 0.5f) ? plane1.read(uint2(texelCoord / 2), 0).rg : float2(0.5f);
            texel = convert_video_sample(p0, p1, u);
        } else {
            float2 ratio = u.sampling.yz / max(size, float2(1.0f));
            int2 taps = clamp(int2(ceil(ratio)), int2(1), int2(8));
            texel = float4(0.0f);
            for (int iy = 0; iy < taps.y; ++iy) {
                for (int ix = 0; ix < taps.x; ++ix) {
                    float2 offset = (float2(float(ix) + 0.5f, float(iy) + 0.5f) / float2(taps) - 0.5f) / max(size, float2(1.0f));
        \(filteredRead)
                }
            }
            texel /= float(taps.x * taps.y);
        }

        \(inversion)float cov = clip_alpha_video(frag, u.clip, u.clipFade);
        if (cov <= 0.0f) return float4(0.0f);

        if (u.fade.z != 0.0f) {
            float fd = dot(frag - u.fadeOrigin.xy, u.fade.xy) * u.fade.z;
            cov *= u.fade.w + (1.0f - u.fade.w) * saturate(fd);
            if (cov <= 0.0f) return float4(0.0f);
        }

        float2 nodeCenter = u.node.xy + u.node.zw * 0.5f;
        float2 nodeHalf = u.node.zw * 0.5f;
        float dBox = sd_rounded_box(frag - nodeCenter, nodeHalf, u.radii);
        cov *= saturate(0.5f - dBox);
        if (cov <= 0.0f) return float4(0.0f);

        float mask = cov * u.color.w;
        return texel * mask;
    }
    """
    }
}
#endif
