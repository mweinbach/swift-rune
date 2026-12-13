#if canImport(Metal) && canImport(QuartzCore)
import Foundation
@preconcurrency import Metal
import QuartzCore

/// A pose has its own immutable draw list and two sets of globals. The moving
/// globals differ only in the final 16 bytes. Ordered blits preserve earlier
/// commands that may still be reading the prior projection or scrollbar.
final class MetalPoseStorage {
    private struct Run {
        var span: Range<Int>
        var moving: Bool
        var glyphs: MTLTexture
        var images: MTLTexture
        var extended: Bool
        var pipeline: MTLRenderPipelineState
    }

    private struct Scratch {
        var buffer: MTLBuffer
        weak var reader: MTLCommandBuffer?

        var available: Bool {
            guard let reader else { return true }
            return reader.status == .completed || reader.status == .error
        }
    }

    let format: MTLPixelFormat
    let generation: UInt64
    private let instances: MTLBuffer
    private let ordinary: MTLBuffer
    private let projected: MTLBuffer
    private let runs: [Run]
    private var captures: [MTLTexture] = []
    private var captureCommand: MTLCommandBuffer?
    private let dummy: MTLTexture?
    private let needsLCD: Bool
    private var staging: [Scratch]
    private weak var lastCommand: MTLCommandBuffer?

    func collectGpuResources(into usage: inout GpuResourceUsage) {
        for texture in captures { usage.add(texture, to: .layerTargetsLive) }
        usage[.instanceBuffers].add(bytes: UInt64(instances.length))
        usage[.instanceBuffers].add(bytes: UInt64(ordinary.length))
        usage[.instanceBuffers].add(bytes: UInt64(projected.length))
        for scratch in staging { usage[.instanceBuffers].add(bytes: UInt64(scratch.buffer.length)) }
    }

    var targetsReady: Bool { captureCommand?.status != .error }

    init?(_ input: PoseArmInput, engine: RenderFrameEngine, format: MTLPixelFormat,
          queue: MTLCommandQueue) throws {
        let device = engine.device
        let uploader = engine.uploader
        let frame = input.frame
        let plan = input.plan
        guard let scopes = PoseLayerCapture.plan(input) else { return nil }
        var stationary: [Int: MTLTexture] = [:]
        if scopes.contains(where: { $0.rect != .zero }) {
            guard let command = queue.makeCommandBuffer() else { return nil }
            command.label = "Rune stationary pose layers"
            // Capture the final appearance including nested opacity and
            // masks. The frame queue orders these writes before sampling.
            for scope in scopes where scope.rect != .zero {
                let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format,
                    width: Int(scope.rect.z), height: Int(scope.rect.w), mipmapped: false)
                desc.usage = [.renderTarget, .shaderRead]
                desc.storageMode = .private
                guard let target = device.makeTexture(descriptor: desc) else { return nil }
                target.label = "Rune stationary chrome"
                try engine.draw(frame: scope.crop(frame), into: target, commandBuffer: command,
                                surfaceRenderer: nil, hook: nil, backdropHook: nil).get()
                stationary[scope.range.lowerBound] = target
                captures.append(target)
            }
            command.commit()
            captureCommand = command
        }
        let byteSource = frame.srgbBlend && (format == .bgra8Unorm || format == .rgba8Unorm)
        let globals = RenderGlobals(viewport: SIMD2(Float(frame.width), Float(frame.height)),
                                    flags: SIMD4(frame.srgbBlend ? 1 : 0, byteSource ? 1 : 0,
                                                 frame.fadeStops.x, frame.fadeStops.y))
        guard let ordinary = uploader.ensureGlobalsBuffer(device: device, globals: globals),
              let projected = uploader.ensureGlobalsBuffer(device: device, globals: globals),
              let vertices = device.makeBuffer(length: max(1, frame.instances.count) * InstanceBytes.stride,
                                               options: .storageModeShared) else { return nil }
        vertices.label = "Rune armed pose instances"
        frame.instances.withUnsafeBytes { bytes in
            if let base = bytes.baseAddress, !bytes.isEmpty { memcpy(vertices.contents(), base, bytes.count) }
        }
        // Preallocate for the ordinary queue depth. Never overwrite an in-flight
        // source even when the client holds a command buffer without committing it.
        var scratch: [Scratch] = []
        for _ in 0..<3 {
            guard let buffer = device.makeBuffer(length: 16 + POSE_MAX_CHROME_QUADS * InstanceBytes.stride,
                                                 options: .storageModeShared) else { return nil }
            buffer.label = "Rune pose writes"
            scratch.append(Scratch(buffer: buffer))
        }
        uploader.selectRuntime(frame.residentTracker)
        let glyphs: [MTLTexture]
        if !frame.usesGlyphAtlasMasks && (frame.maskFills != nil || !frame.glyphPageFills.isEmpty) {
            glyphs = [try uploader.missingImageTexture(device: device)]
        } else {
            // Materialize pending masks once. No atlas jobs may survive an arm.
            glyphs = try uploader.syncGlyphPages(device: device, frame: frame)
        }
        let images = try uploader.requiredImagePages(
            device: device, pages: frame.imagePages, fallback: frame.images, revision: frame.imageRevision,
            patch: frame.imagePatch, pageRevisions: frame.imagePageRevisions, pagePatches: frame.imagePagePatches)
        uploader.prepareBatches(instances: frame.instances, glyphPageCount: glyphs.count, imagePageCount: images.count)
        let bitmapLCD = frame.hasBitmapLCDGlyphs
        let dummy = frame.outlines == nil && bitmapLCD ? try engine.outlineText.dummyOutlineTexture() : nil
        var standard = try engine.pipelineFor(format: format, additive: false, springs: false)
        let lcd = frame.requestsLCD && frame.clearColor.w >= 1
        if frame.outlines != nil || dummy != nil {
            let dual = lcd ? engine.outlineText.pipeline(vertex: engine.uberVert, format: format,
                                                          additive: false, dualSource: true) : nil
            if let text = dual ?? engine.outlineText.pipeline(vertex: engine.uberVert, format: format,
                                                               additive: false, dualSource: false) {
                standard = text
            } else if frame.outlines != nil {
                return nil
            }
        }

        var batches: [Run] = []
        var scopeIndex = 0, skipThrough = 0
        for (span, bind) in uploader.imageBatches {
            if span.upperBound <= skipThrough { continue }
            let image: MTLTexture
            let glyph: MTLTexture
            switch bind {
            case .image(let page):
                glyph = glyphs[0]
                image = images.indices.contains(page) ? images[page] : try uploader.missingImageTexture(device: device)
            case .glyph(let page):
                guard let resolved = RunKind.resolveGlyphPage(page + 1, available: glyphs.count,
                                                               kinds: uploader.batchKinds, span: span) else { return nil }
                glyph = glyphs[resolved]
                image = images[0]
            }
            var index = max(span.lowerBound, skipThrough)
            while index < span.upperBound {
                let start = index
                if scopeIndex < scopes.count, start == scopes[scopeIndex].range.lowerBound {
                    let scope = scopes[scopeIndex]
                    scopeIndex += 1
                    index = scope.range.upperBound + 1
                    skipThrough = index
                    if scope.rect == .zero { continue }
                    guard let texture = stationary[start] else { return nil }
                    // A normal KIND_LAYER composite samples premultiplied
                    // data directly, preserving the resolved alpha edges.
                    var quad = RenderInstance(rect: scope.rect, fill: SIMD4(repeating: 1),
                                              params: SIMD4(0, KIND_LAYER, 0, 0))
                    withUnsafeBytes(of: &quad) { bytes in
                        vertices.contents().advanced(by: start * InstanceBytes.stride)
                            .copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
                    }
                    let pipeline = try engine.pipelineFor(format: format, additive: false, springs: false)
                    batches.append(Run(span: start..<(start + 1), moving: false, glyphs: glyphs[0],
                                       images: texture, extended: false, pipeline: pipeline))
                    continue
                }
                let moving = index >= plan.retainedStart && index < plan.retainedEnd
                let extended = frame.instances[index].needsExtendedPaint
                let limit = index < plan.prefixEnd ? Int(plan.prefixEnd)
                    : moving ? Int(plan.retainedEnd) : span.upperBound
                let stationaryStart = scopeIndex < scopes.count ? scopes[scopeIndex].range.lowerBound : span.upperBound
                let end = min(span.upperBound, limit, stationaryStart)
                guard end > index else { return nil }
                while index < end && frame.instances[index].needsExtendedPaint == extended { index += 1 }
                let pipeline = extended
                    ? try engine.extendedPaintPipeline(format: format, additive: false, springs: false) : standard
                batches.append(Run(span: start..<index, moving: moving, glyphs: glyph,
                                   images: image, extended: extended, pipeline: pipeline))
            }
        }

        guard scopeIndex == scopes.count else { return nil }
        self.format = format
        generation = uploader.bindingGeneration
        instances = vertices
        self.ordinary = ordinary
        self.projected = projected
        runs = batches
        self.dummy = dummy
        needsLCD = lcd
        staging = scratch
    }

    func encode(_ writes: PoseWrites, frame: RenderFrame, clear: SIMD4<Float>,
                engine: RenderFrameEngine, target: MTLTexture, command: MTLCommandBuffer) -> Bool {
        guard target.pixelFormat == format, target.width == frame.width, target.height == frame.height,
              !needsLCD || clear.w >= 1, command.commandQueue.device === engine.device,
              let index = staging.firstIndex(where: { $0.available }) else { return false }
        if let capture = captureCommand {
            guard capture.status != .error else { return false }
            if capture.status == .completed { captureCommand = nil }
            else if capture.commandQueue !== command.commandQueue || command.status != .notEnqueued { return false }
        }
        frame.pinImagesForSubmit(command)
        if let last = lastCommand, last !== command {
            guard last.commandQueue === command.commandQueue, last.status != .notEnqueued,
                  last.status != .error else { return false }
        }
        for quad in writes.plan.chromeQuads() {
            guard quad.instance.needsExtendedPaint == frame.instances[Int(quad.slot)].needsExtendedPaint else {
                return false
            }
        }
        let curves: MTLTexture?
        if let outlines = frame.outlines {
            guard let records = try? engine.outlineText.sync(outlines, readBy: command) else { return false }
            curves = records
        } else {
            curves = dummy
        }
        guard let blit = command.makeRuneBlitCommandEncoder() else { return false }
        let buffer = staging[index].buffer
        staging[index].reader = command
        lastCommand = command
        engine.uploader.atlasesRead(by: command)
        withUnsafeBytes(of: writes.plan.projection) { bytes in
            buffer.contents().copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
        }
        blit.copy(from: buffer, sourceOffset: 0, to: projected, destinationOffset: 32, size: 16)
        var offset = 16
        writes.forEachChrome { chrome in
            withUnsafeBytes(of: chrome.instance) { bytes in
                buffer.contents().advanced(by: offset).copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
            }
            blit.copy(from: buffer, sourceOffset: offset, to: instances,
                      destinationOffset: Int(chrome.slot) * InstanceBytes.stride, size: InstanceBytes.stride)
            offset += InstanceBytes.stride
        }
        blit.endEncoding()
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(clear.x), green: Double(clear.y),
                                                           blue: Double(clear.z), alpha: Double(clear.w))
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        engine.frameDraws.addPass()
        if let curves {
            var geometry = frame.subpixelGeometry
            encoder.setFragmentTexture(curves, index: 2)
            encoder.setFragmentBytes(&geometry, length: MemoryLayout<RenderSubpixelGeometry>.stride, index: 2)
        }
        let clip = writes.plan.clampedScissor(to: SIMD2(UInt32(frame.width), UInt32(frame.height)))
        let region = MTLScissorRect(x: Int(clip.x), y: Int(clip.y), width: Int(clip.z), height: Int(clip.w))
        let full = MTLScissorRect(x: 0, y: 0, width: frame.width, height: frame.height)
        let skipGround = writes.maySkipGround &&
            engine.clearedRange(0..<Int(writes.plan.prefixEnd), frame: frame, target: target, clear: clear).lowerBound == 1
        var moving: Bool?
        for run in runs {
            let span = skipGround && run.span.lowerBound == 0 ? 1..<run.span.upperBound : run.span
            if span.isEmpty { continue }
            if run.moving && (region.width == 0 || region.height == 0) { continue }
            if moving != run.moving {
                moving = run.moving
                let uniform = run.moving ? projected : ordinary
                encoder.setScissorRect(run.moving ? region : full)
                encoder.setVertexBuffer(uniform, offset: 0, index: 1)
                encoder.setFragmentBuffer(uniform, offset: 0, index: 1)
            }
            encoder.setRenderPipelineState(run.pipeline)
            encoder.setFragmentTexture(run.glyphs, index: 0)
            encoder.setFragmentTexture(run.images, index: 1)
            if run.extended {
                var automaticSRGB: UInt32 = run.images.pixelFormat == .rgba8Unorm_srgb ? 1 : 0
                encoder.setFragmentBytes(&automaticSRGB, length: MemoryLayout<UInt32>.stride, index: 3)
            }
            encoder.setVertexBuffer(instances, offset: span.lowerBound * InstanceBytes.stride, index: 0)
            engine.frameDraws.addDraws()
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: span.count)
        }
        encoder.endEncoding()
        return true
    }
}

extension MetalRenderer: PoseRenderer {
    func poseResourcesMatch(_ layout: ArmedGpuLayout) -> Bool {
        guard let storage = metalPose, storage.targetsReady, renderEngine.springBindings == nil,
              UInt64(storage.format.rawValue) == layout.format,
              storage.generation == renderEngine.uploader.bindingGeneration else { return false }
        return drawingPoseFormat == nil || drawingPoseFormat == storage.format
    }

    func preparePoseResources(_ input: PoseArmInput) -> UInt64? {
        let engine = renderEngine
        guard engine.springBindings == nil else { return nil }
        let format = drawingPoseFormat ?? (engine.hasExplicitFormat ? engine.currentFormat
            : (input.frame.srgbBlend ? .bgra8Unorm : .bgra8Unorm_srgb))
        do {
            try MetalTextureLimits.validate(input.frame, viewport: nil, on: device)
            guard let storage = try MetalPoseStorage(input, engine: engine, format: format,
                                                     queue: commandQueue) else { return nil }
            engine.releaseDamageRetained()
            metalPose = storage
            return UInt64(format.rawValue)
        } catch {
            return nil
        }
    }

    func releasePoseResources() { metalPose = nil }

    func drawPoseOnlyWithStats(_ plan: PosePlan, clear: SIMD4<Float>? = nil,
                               into target: MTLTexture, commandBuffer: MTLCommandBuffer) -> PoseSubmit? {
        guard let frame = gpuPose.frame, let storage = metalPose, isPoseArmed(), let writes = gpuPose.writes(plan),
              storage.encode(writes, frame: frame, clear: clear ?? frame.clearColor, engine: renderEngine,
                             target: target, command: commandBuffer) else { return nil }
        renderEngine.layersPool.advanceLayerAge()
        return gpuPose.didSubmit(writes)
    }

    @discardableResult
    func drawPoseOnly(_ plan: PosePlan, clear: SIMD4<Float>? = nil,
                      into target: MTLTexture, commandBuffer: MTLCommandBuffer) -> Bool {
        drawPoseOnlyWithStats(plan, clear: clear, into: target, commandBuffer: commandBuffer) != nil
    }

    func tryDrawStagedPoseOnlyWithStats(_ plan: PosePlan, clear: SIMD4<Float>? = nil,
                                        into target: MTLTexture, commandBuffer: MTLCommandBuffer) -> PoseSubmit? {
        guard let submit = drawPoseOnlyWithStats(plan, clear: clear, into: target, commandBuffer: commandBuffer) else {
            disarmPose()
            return nil
        }
        return submit
    }

    func armAndDrawPose(_ input: PoseArmInput, clear: SIMD4<Float>? = nil,
                        into target: MTLTexture, commandBuffer: MTLCommandBuffer) -> ArmedPoseDraw? {
        drawingPoseFormat = target.pixelFormat
        defer { drawingPoseFormat = nil }
        guard armPoseUI(input), drawPoseOnly(input.plan, clear: clear, into: target, commandBuffer: commandBuffer) else {
            disarmPose()
            return nil
        }
        return ArmedPoseDraw(atlasEpoch: gpuPose.atlasEpoch, bindingEpoch: gpuPose.bindingEpoch)
    }

    func encodeStagedPose(frame: RenderFrame, target: MTLTexture, command: MTLCommandBuffer) -> Bool {
        drawingPoseFormat = target.pixelFormat
        defer { drawingPoseFormat = nil }
        let viewport = SIMD2(UInt32(clamping: target.width), UInt32(clamping: target.height))
        return consumeStagedPose(frame: frame, viewport: viewport) { plan, clear in
            drawPoseOnlyWithStats(plan, clear: clear, into: target, commandBuffer: command)
        }
    }

    public func isPoseArmed() -> Bool { gpuPose.armed.map(poseResourcesMatch) ?? false }
    public func pose16BWrites() -> UInt64 { gpuPose.projectionWrites }
    public func poseChromeQuadWrites() -> UInt64 { gpuPose.chromeQuadWrites }
    public func poseChromeBytes() -> UInt64 { gpuPose.chromeBytes }
    public func poseDraws() -> UInt64 { gpuPose.poseDraws }
    public func lastPoseSubmit() -> PoseSubmit? { gpuPose.lastSubmit }
}
#endif
