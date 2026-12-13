#if canImport(Metal) && canImport(QuartzCore)
import Foundation
@preconcurrency import Metal

/// Atlas captures use a single colour target per packed page. Scratch slots
/// zero and one are reused across direct and reduced passes and across depths.
final class MetalBlurAtlas {
    private struct PipelineKey: Hashable {
        var format: MTLPixelFormat
        var composite: Bool
    }

    private struct Globals {
        var projection: SIMD4<Float>
        var stops: SIMD2<Float>
        var mode: UInt32
        var reserved: UInt32 = 0
    }

    private struct SavedDraw {
        var command: Int
        var offset: Int
        var end: Int
    }

    private struct Resources: @unchecked Sendable {
        let textures: [Int: MTLTexture]
        let buffer: MTLBuffer
    }

    private var pipelines: [PipelineKey: MTLRenderPipelineState] = [:]
    private var refused = Set<PipelineKey>()
    private var targets: [Int: MTLTexture] = [:]
    private var rendered: [Int: LayerRenderReuse.Stamp] = [:]

    func clearRendered() { rendered.removeAll(keepingCapacity: true) }
    private var plan = BlurAtlasPlan()
    private var planning = BlurAtlasPlan.Scratch()
    private var scopes: [LayerPlanScope] = []
    private var draws: [Int: SavedDraw] = [:]
    private var batch: BlurAtlasBatch?
    private var buffer: MTLBuffer?
    private var lastRead: MTLCommandBuffer?
    private(set) var stats = BlurAtlasStats()

    var active: Bool { !plan.pages.isEmpty }
    var pageCount: Int { plan.pages.count }
    var textureBytes: Int {
        targets.values.reduce(0) {
            $0 + $1.width * $1.height * LayerTextureSlot.bytesPerPixel($1.pixelFormat)
        }
    }

    var cpuBytes: Int {
        var total = planning.cpuBytes + DamageMemory.bytes(scopes) + DamageMemory.bytes(plan.pages)
        for page in plan.pages { total += DamageMemory.bytes(page.tiles) }
        total += RenderHeapStorage.mapBytes(targets) + RenderHeapStorage.mapBytes(draws)
        if let batch { total += DamageMemory.bytes(batch.instances) + DamageMemory.bytes(batch.commands) }
        return total
    }

    func collectGpuResources(into usage: inout GpuResourceUsage) {
        for (slot, target) in targets {
            usage.add(target, to: slot < 2 ? .layerBlurScratch : .layerTargetsLive)
        }
        if let buffer { usage[.instanceBuffers].add(bytes: UInt64(buffer.length)) }
    }

    var bytes: Int { textureBytes + (buffer?.length ?? 0) }

    func clear(shaders: Bool = false) {
        reset()
        planning = .init()
        targets.removeAll()
        clearRendered()
        lastRead = nil
        buffer = nil
        if shaders {
            pipelines.removeAll()
            refused.removeAll()
        }
    }

    private func reset() {
        plan = BlurAtlasPlan()
        batch = nil
        scopes.removeAll(keepingCapacity: true)
        draws.removeAll(keepingCapacity: true)
        stats = BlurAtlasStats()
    }

    private func preparePipeline(_ device: MTLDevice, format: MTLPixelFormat, composite: Bool) -> Bool {
        let key = PipelineKey(format: format, composite: composite)
        if pipelines[key] != nil { return true }
        guard !refused.contains(key) else { return false }
        let name = composite ? "atlas_composite" : "atlas_filter"
        do {
            pipelines[key] = try ShaderLibraryCache.makeState(
                named: "blur_atlas", source: RenderShaders.blurAtlasMSL, requiredFunction: name,
                on: device, variant: AnyHashable(key)
            ) { library, _ in
                guard let vertex = library.makeFunction(name: "atlas_vs"),
                      let fragment = library.makeFunction(name: name) else {
                    throw MetalRenderer.RendererError.shaderCompileFailed("Missing blur atlas entry point")
                }
                return try RenderFrameEngine.makePipeline(device: device, vert: vertex, frag: fragment,
                    format: format, additive: false, replacing: !composite)
            }
            return true
        } catch {
            refused.insert(key)
            return false
        }
    }

    func warm(device: MTLDevice, format: MTLPixelFormat, root: MTLPixelFormat) throws {
        guard preparePipeline(device, format: format, composite: false),
              preparePipeline(device, format: root, composite: true),
              preparePipeline(device, format: format, composite: true) else {
            throw MetalRenderer.RendererError.shaderCompileFailed("Failed to prepare isolated blur atlas pipelines")
        }
    }

    /// Reserve all textures and build both composite formats before the
    /// ordinary planner releases any isolated targets. Any failure leaves
    /// the unmodified scopes available for the standalone blur path.
    func prepare(device: MTLDevice, scopes input: [LayerPlanScope], effects: [UInt32],
                 surfacePositions: [UInt32], format: MTLPixelFormat,
                 root: MTLPixelFormat, viewport: SIMD2<UInt32>, enabled: Bool) -> Set<Int> {
        reset()
        // A sharp replacement or an unavailable pipeline no longer samples
        // atlas pages. In-flight command buffers carry their own resources.
        defer { if !active, !targets.isEmpty { clear() } }
        guard enabled else { return [] }
        let limit = min(BlurAtlasPlan.maxDimension, GpuDeviceLimits.metalTextureDimension(device))
        let candidate = BlurAtlasPlan(scopes: input, effects: effects, surfacePositions: surfacePositions,
                                    maxDimension: limit, scratch: &planning)
        guard !candidate.pages.isEmpty else { return [] }
        guard preparePipeline(device, format: format, composite: true),
              preparePipeline(device, format: root, composite: true) else { return [] }
        var required = [Int: SIMD2<UInt32>]()
        let scratch = candidate.scratchNeeds()
        required[0] = scratch.work
        required[1] = scratch.primary
        var consumed = Set<Int>()
        for (index, page) in candidate.pages.enumerated() {
            let old = targets[index + 2].flatMap { texture -> SIMD2<UInt32>? in
                guard texture.pixelFormat == format else { return nil }
                return SIMD2(UInt32(texture.width), UInt32(texture.height))
            }
            required[index + 2] = atlasPageSize(have: old, need: page.size, maxDim: limit, viewport: viewport)
            for tile in page.tiles {
                consumed.insert(tile.layerIndex)
                var i = tile.layerIndex + 1
                while i < input.count && input[i].begin < input[tile.layerIndex].end {
                    consumed.insert(i)
                    i += 1
                }
            }
        }
        if required[1] != nil && !preparePipeline(device, format: format, composite: false) { return [] }
        var next: [Int: MTLTexture] = [:]
        for (slot, size) in required {
            let w = Int(size.x), h = Int(size.y)
            if let texture = targets[slot], texture.width == w, texture.height == h,
               texture.pixelFormat == format {
                next[slot] = texture
            } else {
                let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w,
                    height: h, mipmapped: false)
                desc.usage = [.renderTarget, .shaderRead]
                desc.storageMode = .private
                guard let texture = device.makeTexture(descriptor: desc) else { return [] }
                next[slot] = texture
            }
        }
        rendered = rendered.filter { slot, _ in
            guard let current = targets[slot], let retained = next[slot] else { return false }
            return current === retained
        }
        targets = next
        plan = candidate
        scopes = input
        return consumed
    }

    private static func start(_ command: MTLCommandBuffer, _ target: MTLTexture,
                              clear: MTLClearColor?, counters: FrameDrawCounters) throws -> MTLRenderCommandEncoder {
        let desc = MTLRenderPassDescriptor()
        desc.colorAttachments[0].texture = target
        desc.colorAttachments[0].loadAction = clear == nil ? .load : .clear
        if let clear { desc.colorAttachments[0].clearColor = clear }
        desc.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: desc) else {
            throw MetalRenderer.RendererError.metalUnavailable
        }
        counters.addPass()
        return encoder
    }

    private func issue(_ encoder: MTLRenderCommandEncoder, target: MTLTexture, source: MTLTexture,
                       buffer: MTLBuffer, range: Range<Int>, origin: SIMD2<Float> = .zero,
                       stops: SIMD2<Float>, mode: UInt32, counters: FrameDrawCounters) throws {
        var g = Globals(projection: [origin.x, origin.y, Float(target.width), Float(target.height)],
                        stops: stops, mode: mode)
        let key = PipelineKey(format: target.pixelFormat, composite: mode == 4)
        guard let pipeline = pipelines[key] else {
            throw MetalRenderer.RendererError.shaderCompileFailed("Missing blur atlas pipeline")
        }
        encoder.setRenderPipelineState(pipeline)
        let offset = range.lowerBound * MemoryLayout<RenderInstance>.stride
        encoder.setVertexBuffer(buffer, offset: offset, index: 0)
        encoder.setFragmentBuffer(buffer, offset: offset, index: 0)
        encoder.setVertexBytes(&g, length: MemoryLayout<Globals>.stride, index: 1)
        encoder.setFragmentBytes(&g, length: MemoryLayout<Globals>.stride, index: 1)
        encoder.setFragmentTexture(source, index: 0)
        counters.addDraws()
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: range.count)
    }

    /// Capture each depth before its parent. Nested composites read completed
    /// pages and the two scratch textures can immediately serve the next page.
    func encode(device: MTLDevice, command: MTLCommandBuffer, frame: RenderFrame,
                counters: FrameDrawCounters, directImages: Bool,
                draw: (MTLRenderCommandEncoder, MTLTexture, MTLBuffer, [RenderInstance], Range<Int>) throws -> Void) throws {
        stats = BlurAtlasStats()
        guard active else { return }
        let batch = BlurAtlasBatch(plan: plan, scopes: scopes, instances: frame.instances,
                                   surfacePositions: frame.surfaces.map { $0.beforeInstance })
        let length = batch.instances.count * MemoryLayout<RenderInstance>.stride
        if length == 0 { throw MetalRenderer.RendererError.metalUnavailable }
        // A caller may discard a command buffer before submission. Only
        // completed passes or an ordered predecessor can supply these pixels.
        if let previous = lastRead, previous !== command {
            switch previous.status {
            case .completed: break
            case .committed, .scheduled:
                if previous.commandQueue !== command.commandQueue { clearRendered() }
            default: clearRendered()
            }
        }
        if buffer == nil || (buffer?.length ?? 0) < length ||
           (lastRead != nil && lastRead?.status != .completed && lastRead?.status != .error) {
            buffer = device.makeBuffer(length: length, options: .storageModeShared)
        }
        guard let buffer else { throw MetalRenderer.RendererError.metalUnavailable }
        batch.instances.withUnsafeBytes { bytes in
            if let ptr = bytes.baseAddress { buffer.contents().copyMemory(from: ptr, byteCount: length) }
        }
        lastRead = command
        // Support callers using makeCommandBufferWithUnretainedReferences.
        let resources = Resources(textures: targets, buffer: buffer)
        command.addCompletedHandler { _ in withExtendedLifetime(resources) {} }
        self.batch = batch
        draws.removeAll(keepingCapacity: true)
        var scope = 0
        for j in batch.firstComposite..<batch.commands.count {
            let run = batch.commands[j]
            while scope < scopes.count && scopes[scope].begin < run.args.y { scope += 1 }
            for item in 0..<Int(run.args.x) {
                guard scope < scopes.count else { throw MetalRenderer.RendererError.metalUnavailable }
                let start = Int(scopes[scope].begin), end = Int(scopes[scope].end)
                draws[start] = SavedDraw(command: j, offset: item, end: end)
                while scope < scopes.count && scopes[scope].begin <= end { scope += 1 }
            }
        }
        stats.pages = plan.pages.count
        stats.commands = batch.commands.count
        guard let layer = targets[2] else { throw MetalRenderer.RendererError.metalUnavailable }
        let stamps = LayerRenderReuse.atlasSignatures(frame, scopes: scopes, plan: plan,
            format: MetalLayerFormat.asGpu(layer.pixelFormat), directImages: directImages)
        var skip = false
        var capture: MTLRenderCommandEncoder?
        defer { capture?.endEncoding() }
        for op in batch.commands.prefix(batch.firstComposite) {
            let page = op.page + 2
            guard let target = targets[page] else { throw MetalRenderer.RendererError.metalUnavailable }
            if op.op == .clear {
                skip = stamps[op.page] != .zero && rendered[page] == stamps[op.page]
                rendered[page] = nil
            }
            if skip { stats.commands -= 1; continue }
            switch op.op {
            case .clear:
                capture?.endEncoding()
                capture = nil
                capture = try Self.start(command, target, clear: MTLClearColorMake(0, 0, 0, 0), counters: counters)
            case .capture, .nested:
                guard let capture else { throw MetalRenderer.RendererError.metalUnavailable }
                let s = op.scissor
                capture.setScissorRect(MTLScissorRect(x: Int(s.x), y: Int(s.y), width: Int(s.z), height: Int(s.w)))
                if op.op == .capture {
                    try draw(capture, target, buffer, batch.instances, op.range)
                } else if let source = targets[op.source + 2] {
                    try issue(capture, target: target, source: source, buffer: buffer,
                              range: op.range, stops: frame.fadeStops, mode: 4, counters: counters)
                }
            default:
                capture?.endEncoding()
                capture = nil
                let route: (Int, Int, UInt32)
                switch op.op {
                case .directX: route = (page, 1, 0)
                case .directY: route = (1, page, 1)
                case .prefilter: route = (page, 0, 2)
                case .reducedX: route = (0, 1, 0)
                case .reducedY: route = (1, 0, 1)
                case .resolve: route = (0, page, 3)
                default: throw MetalRenderer.RendererError.metalUnavailable
                }
                guard let src = targets[route.0], let dst = targets[route.1] else {
                    throw MetalRenderer.RendererError.metalUnavailable
                }
                let enc = try Self.start(command, dst, clear: nil, counters: counters)
                defer { enc.endEncoding() }
                try issue(enc, target: dst, source: src, buffer: buffer, range: op.range, stops: .zero,
                          mode: route.2, counters: counters)
                stats.blurPasses += 1
            }
        }
        for (i, stamp) in stamps.enumerated() { rendered[i + 2] = stamp }
    }

    func contains(_ index: Int) -> Bool { draws[index] != nil }

    func composite(at index: Int, before limit: Int, command: MTLCommandBuffer, target: MTLTexture,
                   origin: SIMD2<Float>, clear: MTLClearColor?, scissor: MTLScissorRect?,
                   stops: SIMD2<Float>, counters: FrameDrawCounters) throws -> Int {
        guard let batch, let first = draws[index], let buffer else {
            throw MetalRenderer.RendererError.metalUnavailable
        }
        let run = batch.commands[first.command]
        guard let src = targets[run.page + 2] else { throw MetalRenderer.RendererError.metalUnavailable }
        var count = 1
        var end = first.end + 1
        while end < limit, let next = draws[end], next.command == first.command, next.end < limit {
            end = next.end + 1
            count += 1
        }
        let enc = try Self.start(command, target, clear: clear, counters: counters)
        defer { enc.endEncoding() }
        if let scissor { enc.setScissorRect(scissor) }
        let start = run.range.lowerBound + first.offset
        try issue(enc, target: target, source: src, buffer: buffer, range: start..<(start + count),
                  origin: origin, stops: stops, mode: 4, counters: counters)
        return end
    }
}

extension MetalRenderer {
    public func blurAtlasStats() -> BlurAtlasStats { renderEngine.layersPool.blurAtlas.stats }
}

extension RenderFrameEngine {
    var allowsBlurAtlas: Bool {
        springBindings == nil && breakers.isUsable(.layerBlur) &&
            ShaderSourceRegistry.shared.override(named: "shader") == nil &&
            ShaderSourceRegistry.shared.override(named: "extended_paint") == nil &&
            ShaderSourceRegistry.shared.override(named: "layer_blur") == nil
    }

    /// Captured instances use translated coordinates. Page numbers still
    /// belong to the original frame but offsets are in the atlas buffer.
    func drawBlurCapture(_ encoder: MTLRenderCommandEncoder, target: MTLTexture,
                         buffer: MTLBuffer, records: [RenderInstance], span: Range<Int>,
                         globals: RenderGlobals, glyphPages: [MTLTexture], imagePages: [MTLTexture],
                         defaultImage: MTLTexture?, missing: MTLTexture?, curves: MTLTexture?,
                         dummy: MTLTexture?, geometry: RenderSubpixelGeometry) throws {
        var g = globals
        g.projection = SIMD4(0, 0, Float(target.width), Float(target.height))
        encoder.setVertexBytes(&g, length: MemoryLayout<RenderGlobals>.stride, index: 1)
        encoder.setFragmentBytes(&g, length: MemoryLayout<RenderGlobals>.stride, index: 1)
        var previous: Bool?
        func emit(_ range: Range<Int>, extended: Bool, page: RenderBatchBind) throws {
            guard !range.isEmpty else { return }
            let format = target.pixelFormat
            if previous != extended {
                let current: MTLRenderPipelineState
                if extended {
                    current = try extendedPaintPipeline(format: format, additive: false, springs: false)
                } else if let active = curves ?? dummy, let outline = outlineText.pipeline(
                    vertex: uberVert, format: format, additive: false, dualSource: false
                ) {
                    current = outline
                    encoder.setFragmentTexture(active, index: 2)
                    var display = geometry
                    encoder.setFragmentBytes(&display, length: MemoryLayout<RenderSubpixelGeometry>.stride, index: 2)
                    outlineText.recordDraw(dualSource: false)
                } else if curves != nil {
                    throw MetalRenderer.RendererError.shaderCompileFailed("Missing outline pipeline for blur capture")
                } else {
                    current = try pipelineFor(format: format, additive: false, springs: false)
                }
                encoder.setRenderPipelineState(current)
                previous = extended
            }
            let image: MTLTexture?
            switch page {
            case .image(let index):
                encoder.setFragmentTexture(glyphPages.first, index: 0)
                image = imagePages.indices.contains(index) ? imagePages[index] : (index == 0 ? defaultImage : missing)
            case .glyph(let index):
                let i = index + 1
                if !glyphPages.indices.contains(i), records[range].contains(where: { $0.params.y == KIND_GLYPH }) {
                    return
                }
                encoder.setFragmentTexture(glyphPages.indices.contains(i) ? glyphPages[i] : glyphPages.first, index: 0)
                image = defaultImage
            }
            encoder.setFragmentTexture(image, index: 1)
            if extended {
                var srgb: UInt32 = image?.pixelFormat == .rgba8Unorm_srgb ? 1 : 0
                encoder.setFragmentBytes(&srgb, length: MemoryLayout<UInt32>.stride, index: 3)
            }
            encoder.setVertexBuffer(buffer, offset: range.lowerBound * MemoryLayout<RenderInstance>.stride, index: 0)
            frameDraws.addDraws()
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: range.count)
        }

        var start = span.lowerBound
        var page = RenderBatchBind.image(0)
        var extended = false
        for index in span {
            let instance = records[index]
            var next = page
            switch instance.primitiveKind {
            case .image:
                next = .image(instance.params.x < 1 ? 0 : Int(exactly: instance.params.x.rounded(.towardZero)) ?? Int.max)
            case .glyph:
                if instance.params.z >= 1 {
                    next = .glyph((Int(exactly: instance.params.z.rounded(.towardZero)) ?? Int.max) - 1)
                } else if case .glyph = page { next = .image(0) }
            default: break
            }
            if next != page || extended != instance.needsExtendedPaint {
                try emit(start..<index, extended: extended, page: page)
                extended = instance.needsExtendedPaint
                page = next
                start = index
            }
        }
        try emit(start..<span.upperBound, extended: extended, page: page)
    }
}
#endif
