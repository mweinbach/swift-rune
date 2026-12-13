#if canImport(Metal) && canImport(QuartzCore)
import Foundation
@preconcurrency import Metal
import RuneRef

/// Owned by LayersPool so masks follow the same command ordering and
/// invalidation as other layer textures. They never enter the color target
/// free list, which assumes a single pixel format across the entire pool.
final class MetalShadowMasks {
    struct Key: Hashable {
        let stamp: LayerRenderReuse.Stamp
        let sigma: Float
        let size: SIMD2<UInt32>
    }

    private struct Cached {
        let texture: MTLTexture
        var frame: UInt64
        var bytes: UInt64 { UInt64(texture.width * texture.height) }
    }

    private struct Scratch {
        let texture: MTLTexture
        let frame: UInt64
        var bytes: UInt64 {
            let stride = texture.pixelFormat == .r8Unorm ? 1 : texture.pixelFormat == .rgba16Float ? 8 : 4
            return UInt64(texture.width * texture.height * stride)
        }
    }

    private var masks: [Key: Cached] = [:]
    private var spare: [Scratch] = []
    private var frame: UInt64 = 0
    var stats = DropShadowStats()

    func acquire(device: MTLDevice, width: Int, height: Int, format: MTLPixelFormat) throws -> MTLTexture {
        if let index = spare.lastIndex(where: {
            $0.texture.width == width && $0.texture.height == height && $0.texture.pixelFormat == format
        }) {
            let item = spare.remove(at: index)
            stats.scratchBytes -= item.bytes
            return item.texture
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format,
            width: width, height: height, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.shaderRead, .renderTarget]
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw MetalRenderer.RendererError.shaderCompileFailed("Failed to allocate drop shadow surface")
        }
        texture.label = format == .r8Unorm ? "rune.shadow.alpha" : "rune.shadow.accumulation"
        return texture
    }

    func recycle(_ texture: MTLTexture) {
        let item = Scratch(texture: texture, frame: frame)
        if item.bytes > 16 * 1024 * 1024 { return }
        spare.append(item)
        stats.scratchBytes += item.bytes
        while stats.scratchBytes > 16 * 1024 * 1024 || spare.count > 16 {
            stats.scratchBytes -= spare.removeFirst().bytes
        }
    }

    func lookup(_ key: Key) -> MTLTexture? {
        guard key.stamp != .zero, let item = masks[key] else {
            stats.cacheMisses &+= 1
            return nil
        }
        masks[key]?.frame = frame
        stats.cacheHits &+= 1
        return item.texture
    }

    func retain(_ texture: MTLTexture, key: Key) -> Bool {
        let value = Cached(texture: texture, frame: frame)
        guard key.stamp != .zero, value.bytes <= 8 * 1024 * 1024 else { return false }
        if let old = masks.updateValue(value, forKey: key) { stats.cacheBytes -= old.bytes }
        stats.cacheBytes += value.bytes
        stats.cacheCount = UInt64(masks.count)
        return true
    }

    func endFrame() {
        guard !masks.isEmpty || !spare.isEmpty else { return }
        for (key, item) in masks where frame &- item.frame > 8 {
            stats.cacheBytes -= item.bytes
            masks.removeValue(forKey: key)
        }
        while stats.cacheBytes > 8 * 1024 * 1024 || masks.count > 128 {
            guard let oldest = masks.min(by: { $0.value.frame < $1.value.frame }) else { break }
            stats.cacheBytes -= oldest.value.bytes
            masks.removeValue(forKey: oldest.key)
        }
        stats.cacheCount = UInt64(masks.count)
        while let first = spare.first, frame &- first.frame > 8 {
            stats.scratchBytes -= spare.removeFirst().bytes
        }
        frame &+= 1
    }

    func collectGpuResources(into usage: inout GpuResourceUsage) {
        for item in masks.values { usage.add(item.texture, to: .layerTargetsRetained) }
        for item in spare { usage.add(item.texture, to: .layerTargetsSpare) }
    }

    func trim(all: Bool) {
        spare.removeAll()
        stats.scratchBytes = 0
        if all {
            masks.removeAll()
            stats.cacheBytes = 0
            stats.cacheCount = 0
        }
    }
}

/// Keep all referenced textures alive for unretained command buffers even
/// if a subsequent draw evicts a mask or the host trims its idle resources.
private final class ShadowReaders: @unchecked Sendable {
    var textures: [MTLTexture] = []
}

private struct ShadowPlacement {
    var source, target, clip: SIMD4<Float>
    var fade: SIMD4<UInt32>
    var hole, stops: SIMD4<Float>
}

extension RenderFrameEngine {
    struct ShadowPipelineKey: Hashable {
        var format: MTLPixelFormat
        var mode: BlendMode
    }

    private func shadowPipeline(_ format: MTLPixelFormat, _ mode: BlendMode) throws -> MTLRenderPipelineState {
        let key = ShadowPipelineKey(format: format, mode: mode)
        if let state = shadowPipelines[key] { return state }
        let alpha = format == .r8Unorm
        let function = alpha ? "shadow_alpha" : "shadow_compose"
        let pipeline = try ShaderLibraryCache.makeState(
            named: "drop_shadow", source: RenderShaders.dropShadowMSL,
            requiredFunction: function + "_fs", on: device, variant: key
        ) { library, _ in
            guard let vs = library.makeFunction(name: function + "_vs"),
                  let fs = library.makeFunction(name: function + "_fs") else {
                throw MetalRenderer.RendererError.shaderCompileFailed("Missing drop shadow entry points")
            }
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vs
            descriptor.fragmentFunction = fs
            let attachment = descriptor.colorAttachments[0]!
            attachment.pixelFormat = format
            if !alpha { blendModeState(mode).apply(to: attachment) }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        shadowPipelines[key] = pipeline
        return pipeline
    }

    func drawDropShadow(command: MTLCommandBuffer, source: MTLTexture, sourceRect: SIMD4<Float>,
                        target: MTLTexture, parent: SIMD4<Float>, parentAdditive: Bool,
                        scissor: MTLScissorRect?, marker: RenderInstance, globals: RenderGlobals,
                        draw: LayerDropShadowDraw, content: SIMD4<Float>, stamp: LayerRenderReuse.Stamp) throws {
        let masks = layersPool.shadowMasks
        let size = SIMD2(UInt32(content.z), UInt32(content.w))
        let srcInfo = SIMD4(content.x - sourceRect.x, content.y - sourceRect.y, sourceRect.z, sourceRect.w)
        let additive = marker.layerBlend == .plusLighter
        var scratch: [MTLTexture] = []
        let readers = command.retainedReferences ? nil : ShadowReaders()
        defer {
            for tex in scratch { masks.recycle(tex) }
            if let readers { command.addCompletedHandler { _ in withExtendedLifetime(readers) {} } }
        }

        func encoder(for texture: MTLTexture, action: MTLLoadAction) throws -> MTLRenderCommandEncoder {
            let descriptor = MTLRenderPassDescriptor()
            let color = descriptor.colorAttachments[0]!
            color.texture = texture
            color.loadAction = action
            color.storeAction = .store
            if action == .clear { color.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0) }
            guard let encoder = command.makeRenderCommandEncoder(descriptor: descriptor) else {
                throw MetalRenderer.RendererError.shaderCompileFailed("Missing drop shadow render encoder")
            }
            readers?.textures.append(texture)
            frameDraws.addPass()
            frameDraws.addDraws()
            layersPool.recordExtraPass()
            return encoder
        }

        func alphaMask(_ sigma: Float) throws -> MTLTexture {
            let key = MetalShadowMasks.Key(stamp: stamp, sigma: sigma, size: size)
            if let cached = masks.lookup(key) { return cached }
            let pipeline = try shadowPipeline(.r8Unorm, .normal)
            var input = source
            let passes = DropShadowBlurUniforms.passes(size: size, sigma: sigma, srcInfo: srcInfo,
                                                        additive: additive)
            for var pass in passes {
                let output = try masks.acquire(device: device, width: Int(pass.config.x),
                                               height: Int(pass.config.y), format: .r8Unorm)
                let enc = try encoder(for: output, action: .dontCare)
                enc.setRenderPipelineState(pipeline)
                enc.setFragmentBytes(&pass, length: MemoryLayout<DropShadowBlurUniforms>.stride, index: 0)
                enc.setFragmentTexture(input, index: 0)
                readers?.textures.append(input)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
                masks.stats.blurPassesEncoded &+= 1
                if input !== source { masks.recycle(input) }
                input = output
            }
            if !masks.retain(input, key: key) { scratch.append(input) }
            return input
        }

        let slots = draw.resolveSigmaSlots()
        var mapping: [SIMD4<Float>] = [], sizes: [SIMD4<Float>] = []
        var textures: [MTLTexture] = []
        for sigma in slots.sigmas.prefix(slots.distinct) {
            let texture = try alphaMask(sigma)
            let (pad, padded, reduced) = dropShadowBlurDimensions(contentSize: size, sigma: sigma)
            let scale = reduced / padded
            mapping.append(SIMD4(pad, scale.x, scale.y, 0))
            sizes.append(SIMD4(reduced.x, reduced.y, 0, 0))
            textures.append(texture)
        }
        let batches = DropShadowBatch.plan(draw, content: content, mapping: mapping, size: sizes, slots: slots.map)
        let mode: BlendMode = marker.layerBlendMode == .normal && parentAdditive ? .plusLighter : marker.layerBlendMode

        func compose(to output: MTLTexture, at area: SIMD4<Float>, uniforms: DropShadowCompositeUniforms,
                     inputs: [MTLTexture], action: MTLLoadAction) throws {
            let final = output === target
            let pipeline = try shadowPipeline(output.pixelFormat, final ? mode : .normal)
            let enc = try encoder(for: output, action: action)
            enc.setRenderPipelineState(pipeline)
            if final, let scissor { enc.setScissorRect(scissor) }
            let viewport = SIMD4(area.x, area.y, Float(output.width), Float(output.height))
            var place = ShadowPlacement(source: sourceRect, target: viewport, clip: marker.clip,
                fade: marker.fade, hole: marker.radii,
                stops: SIMD4(globals.flags.z, globals.flags.w, marker.fill.w, additive ? 1 : 0))
            var cast = uniforms
            enc.setVertexBytes(&place, length: MemoryLayout<ShadowPlacement>.stride, index: 0)
            enc.setFragmentBytes(&place, length: MemoryLayout<ShadowPlacement>.stride, index: 0)
            enc.setVertexBytes(&cast, length: MemoryLayout<DropShadowCompositeUniforms>.stride, index: 1)
            enc.setFragmentBytes(&cast, length: MemoryLayout<DropShadowCompositeUniforms>.stride, index: 1)
            enc.setFragmentTexture(source, index: 0)
            readers?.textures.append(source)
            readers?.textures.append(contentsOf: inputs)
            for i in 0..<MAX_DROP_SHADOW_BLUR_SLOTS {
                enc.setFragmentTexture(i < inputs.count ? inputs[i] : source, index: i + 1)
            }
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            enc.endEncoding()
        }

        if batches.count == 1 {
            let batch = batches[0]
            try compose(to: target, at: parent, uniforms: batch.uniforms,
                        inputs: batch.indices.map { textures[Int($0)] }, action: .load)
            return
        }
        // Allocate only the visibly affected rectangle. The accumulation passes
        // run without clipping or grouping opacity, applied once at the end.
        let reach = draw.reachPx
        let x = max(parent.x, floorf(sourceRect.x - reach.x))
        let y = max(parent.y, floorf(sourceRect.y - reach.y))
        let r = min(parent.x + parent.z, ceilf(sourceRect.x + sourceRect.z + reach.z))
        let b = min(parent.y + parent.w, ceilf(sourceRect.y + sourceRect.w + reach.w))
        guard r > x, b > y else { return }
        let rect = SIMD4(x, y, r - x, b - y)
        let accumulation = try masks.acquire(device: device, width: Int(ceilf(rect.z)), height: Int(ceilf(rect.w)),
                                             format: layersPool.layerFormat)
        scratch.append(accumulation)
        for (index, batch) in batches.enumerated() {
            try compose(to: accumulation, at: rect, uniforms: batch.uniforms,
                        inputs: batch.indices.map { textures[Int($0)] }, action: index == 0 ? .clear : .load)
            masks.stats.accumulationPasses &+= 1
        }
        var final = DropShadowCompositeUniforms()
        final.reach = reach
        final.originMeta.w = 2
        final.blurMap[0] = SIMD4(x, y, 0, 0)
        final.blurSize[0] = SIMD4(rect.z, rect.w, 0, 0)
        try compose(to: target, at: parent, uniforms: final, inputs: [accumulation], action: .load)
    }
}
#endif
