#if canImport(Metal)
import Metal
#endif

/// How a secondary render pass starts. A clear color uses premultiplied
/// components in the same working color space as RenderFrame.clearColor.
public enum ScaledTargetLoad: Sendable, Equatable {
    case load
    case clear(SIMD4<Float>)

    internal var loadsContents: Bool { self == .load }
}

extension ScaledPaint {
    /// Select complete painter scopes, rebasing the side tables together
    /// with their markers. Slicing inside a layer would lose its clip,
    /// transform, backdrop and group opacity.
    public func prepareScaled(range: Range<UInt32>? = nil,
                              load: ScaledTargetLoad = .clear(.zero)) throws -> RenderFrame {
        let range = range ?? instanceRange()
        let all = instanceRange()
        guard range.lowerBound <= range.upperBound, range.upperBound <= all.upperBound,
              let start = Int(exactly: range.lowerBound),
              let end = Int(exactly: range.upperBound) else {
            throw SubtreeCaptureError("scaled draw range exceeds the instance list")
        }
        guard frame.width > 0, frame.height > 0 else {
            throw SubtreeCaptureError("scaled draw needs a nonempty target")
        }
        guard frame.elidedLayers.isEmpty else {
            throw SubtreeCaptureError("scaled draw needs a complete, non-elided paint")
        }
        var copy = frame
        switch load {
        case .load: copy.clearColor = .zero
        case .clear(let rgba): copy.clearColor = rgba
        }
        // Live layer residents belong to the window's renderer. A scaled
        // pass always brings its own complete descriptions and atlas data.
        copy.residentTracker = nil
        if range == all { return copy }

        var depth = 0
        for index in 0..<end {
            if index == start && depth != 0 {
                throw SubtreeCaptureError("scaled draw starts inside a layer")
            }
            switch frame.instances[index].params.y {
            case KIND_LAYER: depth += 1
            case KIND_LAYER_END:
                guard depth > 0 else { throw SubtreeCaptureError("unpaired layer end in scaled draw") }
                depth -= 1
            default: break
            }
        }
        guard depth == 0 else { throw SubtreeCaptureError("scaled draw ends inside a layer") }

        copy.instances = Array(frame.instances[start..<end])
        copy.marks = Array(frame.marks.dropFirst(start).prefix(end - start))
        let offset = range.lowerBound
        func shifted<T>(_ records: [T], _ index: WritableKeyPath<T, UInt32>) -> [T] {
            records.compactMap { record in
                let original = record[keyPath: index]
                guard range.contains(original) else { return nil }
                var record = record
                record[keyPath: index] = original - offset
                return record
            }
        }
        copy.surfaces = frame.surfaces.compactMap { surface in
            // A trailing surface may sit immediately after the final
            // primitive, at index frame.instances.count.
            guard surface.beforeInstance >= offset, surface.beforeInstance <= range.upperBound else { return nil }
            var surface = surface
            surface.beforeInstance -= offset
            return surface
        }
        copy.elementShaders = shifted(frame.elementShaders, \.layerInstance)
        copy.filters.layerMasks = shifted(frame.filters.layerMasks, \.layerInstance)
        copy.filters.layerMotionBlurs = shifted(frame.filters.layerMotionBlurs, \.layerInstance)
        copy.filters.layerDropShadows = shifted(frame.filters.layerDropShadows, \.layerInstance)
        copy.filters.layerScrollFadeBlurs = frame.filters.layerScrollFadeBlurs.compactMap { original in
            guard range.contains(original.layerInstance) else { return nil }
            var draw = original
            draw.rebase(to: original.layerInstance - offset)
            return draw
        }
        copy.filters.backdropFilters = shifted(frame.filters.backdropFilters, \.instance)
        copy.refreshStickyMarkerHashes()
        return copy
    }

    internal func checkTarget(width: Int, height: Int) throws {
        guard frame.width == width, frame.height == height else {
            throw SubtreeCaptureError("scaled paint is \(frame.width)x\(frame.height), target is \(width)x\(height)")
        }
    }
}

extension CompositorFrame {
    public func paintAtScale(_ scale: Float) -> Result<ScaledPaint, SubtreeCaptureError> {
        // A mounted compositor already owns a complete display list. Share
        // its COW storage only for an exact, already-grayscale walk. Layers
        // elided against the window cache cannot move to a second renderer.
        if let frame = renderFrame, scale.isFinite, scale > 0, scale.bitPattern == runtime.pixelScale.bitPattern,
           frame.width > 0, frame.height > 0,
           frame.width <= MAX_SUBTREE_CAPTURE_DIM, frame.height <= MAX_SUBTREE_CAPTURE_DIM,
           UInt64(frame.width) * UInt64(frame.height) * 4 <= MAX_SUBTREE_CAPTURE_BYTES,
           Float(frame.width) == (runtime.viewport.x * scale).rounded(),
           Float(frame.height) == (runtime.viewport.y * scale).rounded(),
           frame.elidedLayers.isEmpty, !frame.requestsLCD,
           runtime.textSystem.smoothing.drawn(lcdOK: false) == runtime.textSystem.smoothing {
            return .success(ScaledPaint(frame: frame, scale: scale))
        }
        return runtime.paintAtScale(scale)
    }

    public func paintRectAtScale(_ rect: SIMD4<Float>, scale: Float) -> Result<ScaledPaint, SubtreeCaptureError> {
        runtime.paintRectAtScale(rect, scale: scale)
    }

    public func paintSubtreeAtScale(_ key: String, scale: Float) -> Result<ScaledPaint, SubtreeCaptureError> {
        runtime.paintSubtreeAtScale(key, scale: scale)
    }

    /// Render to a caller-owned framebuffer on the current OpenGL context.
    /// This does not consume or suppress the ordinary window UI pass.
    @discardableResult
    public func drawUIAtScale(_ scale: Float, into target: OpenGLCompositorTarget,
                              format: GpuTextureFormat = .rgba8Unorm,
                              load: ScaledTargetLoad = .clear(.zero)) throws -> (width: UInt32, height: UInt32) {
        let paint = try paintAtScale(scale).get()
        try drawScaledRange(paint, into: target, format: format, load: load)
        return paint.size
    }

    public func drawScaledRange(_ paint: ScaledPaint, into target: OpenGLCompositorTarget,
                                format: GpuTextureFormat = .rgba8Unorm, load: ScaledTargetLoad = .clear(.zero),
                                range: Range<UInt32>? = nil, withEffects hook: CompositorEffectHook? = nil) throws {
        try withScaledPass {
            guard let draw = drawScaledGL else { throw CompositorError.effectPassUnavailable }
            try paint.checkTarget(width: target.pixelSize.width, height: target.pixelSize.height)
            try draw(paint, target.framebuffer, format, load, range, hook)
        }
    }

    #if canImport(Metal)
    /// Encode the scaled repaint on the live command buffer. The caller
    /// owns the texture and can sample it later on the same command buffer.
    @discardableResult
    public func drawUIAtScale(_ scale: Float, into target: MTLTexture,
                              load: ScaledTargetLoad = .clear(.zero)) throws -> (width: UInt32, height: UInt32) {
        let paint = try paintAtScale(scale).get()
        try drawScaledRange(paint, into: target, load: load)
        return paint.size
    }

    public func drawScaledRange(_ paint: ScaledPaint, into target: MTLTexture,
                                load: ScaledTargetLoad = .clear(.zero), range: Range<UInt32>? = nil,
                                withEffects hook: CompositorEffectHook? = nil) throws {
        try withScaledPass {
            guard let renderer, let commandBuffer else { throw CompositorError.effectPassUnavailable }
            try renderer.drawScaledTargetRangeWith(paint, into: target, commandBuffer: commandBuffer,
                                                   load: load, range: range, withEffects: hook)
        }
    }
    #endif
}

#if canImport(Metal)
extension MetalRenderer {
    /// Isolated uploads, layer plans and native surfaces leave the window's
    /// instance history and any armed retained pose intact.
    public func drawScaledTargetRangeWith(_ paint: ScaledPaint, into target: MTLTexture,
                                          commandBuffer: MTLCommandBuffer,
                                          load: ScaledTargetLoad = .clear(.zero), range: Range<UInt32>? = nil,
                                          withEffects hook: CompositorEffectHook? = nil) throws {
        try paint.checkTarget(width: target.width, height: target.height)
        guard target.device === device, commandBuffer.device === device, target.textureType == .type2D,
              target.sampleCount == 1, target.usage.isEmpty || target.usage.contains(.renderTarget) else {
            throw SubtreeCaptureError("scaled draw needs a single-sample Metal render target on this device")
        }
        if let padded = paint.shiftedForPad(maxDimension: gpuHandle()?.limits.maxTextureDimension2D
                                          ?? MAX_SUBTREE_CAPTURE_DIM, range: range) {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: target.pixelFormat, width: padded.frame.width, height: padded.frame.height, mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = [.renderTarget, .shaderRead]
            guard let source = device.makeTexture(descriptor: descriptor) else {
                throw SubtreeCaptureError("could not allocate scaled backdrop texture")
            }
            source.label = "rune.scaled.backdrop"
            try drawScaledTargetRangeWith(padded, into: source, commandBuffer: commandBuffer,
                                          load: load.loadsContents ? .clear(.zero) : load)
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = load.loadsContents ? .load : .clear
            pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
            pass.colorAttachments[0].storeAction = .store
            let pipeline = try renderEngine.pipelineFor(format: target.pixelFormat, additive: false, springs: false)
            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
                throw SubtreeCaptureError("could not encode scaled backdrop crop")
            }
            defer { encoder.endEncoding() }
            var quad = RenderInstance(
                rect: SIMD4(-Float(paint.backdropPad.x), -Float(paint.backdropPad.y),
                            Float(source.width), Float(source.height)),
                fill: SIMD4(repeating: 1), params: SIMD4(0, KIND_LAYER, 0, 0))
            var globals = RenderGlobals(viewport: SIMD2(Float(target.width), Float(target.height)),
                flags: SIMD4(paint.srgbBlend ? 1 : 0, 0, paint.fadeStops.x, paint.fadeStops.y))
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBytes(&quad, length: MemoryLayout<RenderInstance>.stride, index: 0)
            encoder.setVertexBytes(&globals, length: MemoryLayout<RenderGlobals>.stride, index: 1)
            encoder.setFragmentBytes(&globals, length: MemoryLayout<RenderGlobals>.stride, index: 1)
            encoder.setFragmentTexture(source, index: 0)
            encoder.setFragmentTexture(source, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
            return
        }
        let frame = try paint.prepareScaled(range: range, load: load)
        let child = try scaledRenderer ?? makeSurfaceRenderer()
        scaledRenderer = child
        var failure: (any Error)?
        var effect: EffectHook?
        if let hook = CompositorEffectPass.hook(hook, for: range) {
            effect = { encoder, site in
                guard failure == nil else { return }
                do { try hook(CompositorEffectPass(site: site, openGL: nil, metalEncoder: encoder)) }
                catch { failure = error }
            }
        }
        let surfaces = child.acquireSurfaceRenderer(frame.surfaces, pixelFormat: target.pixelFormat, synchronous: true)
        try child.withSyncElementShaders {
            try child.renderEngine.draw(frame: frame, into: target, commandBuffer: commandBuffer,
                                        surfaceRenderer: surfaces, hook: effect, backdropHook: nil,
                                        loadExisting: load.loadsContents).get()
        }
        if let failure { throw failure }
    }
}
#endif

extension OffscreenGPURenderer {
    /// Render to an existing capture texture. Subsequent commands enqueued
    /// on the same capture device see the result without a CPU readback.
    public func drawScaledTargetRangeWith(_ paint: ScaledPaint, into target: GpuFrameTexture,
                                          load: ScaledTargetLoad = .clear(.zero), range: Range<UInt32>? = nil,
                                          withEffects hook: CompositorEffectHook? = nil) throws {
        guard target.device.renderer === self, target.usage.contains(.renderAttachment) else {
            throw SubtreeCaptureError("scaled draw target must be a render attachment on this device")
        }
        try paint.checkTarget(width: target.width, height: target.height)
        #if canImport(Metal)
        guard let commands = metal.commandQueue.makeCommandBuffer() else {
            throw SubtreeCaptureError("could not allocate scaled render command buffer")
        }
        try metal.drawScaledTargetRangeWith(paint, into: target.metalTexture, commandBuffer: commands,
                                            load: load, range: range, withEffects: hook)
        commands.commit()
        #elseif canImport(CRuneOffscreenGL)
        try context.makeCurrent()
        try gl.drawScaledTargetRangeWith(paint, framebuffer: target.glFramebuffer, format: target.format,
                                         load: load, range: range, hook: hook)
        #else
        throw OffscreenRenderError.unavailable("No scaled capture backend on this target")
        #endif
    }
}
