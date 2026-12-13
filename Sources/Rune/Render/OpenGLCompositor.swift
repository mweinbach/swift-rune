#if canImport(CRuneGL)
import CRuneGL
#if canImport(Metal)
import Metal
#endif

/// A C callback cannot capture a Swift closure. This object lives for one synchronous GL draw.
private final class OpenGLEffectDispatch {
    let frame: RenderFrame
    let resolve: RuneGLResolve
    let hook: CompositorEffectHook
    let handle: OpaquePointer
    var failure: (any Error)?
    private var nextInstance = 0
    private var effectIndex: UInt32 = 0
    private var layers: [(opacity: Float, turn: Float)] = []

    init(frame: RenderFrame, resolve: @escaping RuneGLResolve, handle: OpaquePointer, hook: @escaping CompositorEffectHook) {
        self.frame = frame
        self.handle = handle
        self.resolve = resolve
        self.hook = hook
    }

    func draw(index: Int, framebuffer: UInt32, backdrop: UInt32, width: Int, height: Int,
              origin: SIMD2<Float>) -> Int32 {
        guard frame.instances.indices.contains(index) else { return 0 }
        if nextInstance > index {
            // Multiple damage rectangles can reach the same slot. Rebuild
            // its painter position when a new rectangle starts earlier.
            nextInstance = 0
            layers.removeAll(keepingCapacity: true)
            effectIndex = 0
        }
        for i in nextInstance..<index {
            let item = frame.instances[i]
            if item.params.y == KIND_LAYER {
                let inherited = layers.last ?? (opacity: 1, turn: 0)
                layers.append((inherited.opacity * item.fill.w,
                               item.border.y == 0 ? inherited.turn : item.border.y))
            } else if item.params.y == KIND_LAYER_END {
                _ = layers.popLast()
            } else if item.params.y == KIND_EFFECT {
                effectIndex &+= 1
            }
        }
        nextInstance = index + 1
        let item = frame.instances[index]
        let mark = frame.marks.indices.contains(index) && frame.marks[index] != 0
            ? frame.marks[index] : effectMark(item)
        let size = (width: width, height: height)
        let target = OpenGLCompositorTarget(framebuffer: framebuffer, pixelSize: size,
                                            resolve: resolve, backdropTexture: backdrop == 0 ? nil : backdrop)
        let layer = layers.last ?? (opacity: 1, turn: 0)
        var isolated: Int32 = 0
        let format: GpuTextureFormat
        switch rune_gl_effect_target(handle, &isolated) {
        case 0x881A: format = .rgba16Float     // GL_RGBA16F
        case 0x8C43: format = .rgba8UnormSrgb  // GL_SRGB8_ALPHA8
        case 0x8058: format = .rgba8Unorm      // GL_RGBA8
        case 0x8059: format = .rgb10a2Unorm   // GL_RGB10_A2
        default:
            failure = CompositorError.effectPassUnavailable
            return 0
        }
        var scissor = SIMD4<UInt32>.zero
        withUnsafeMutableBytes(of: &scissor) { bytes in
            rune_gl_effect_scissor(handle, bytes.bindMemory(to: UInt32.self).baseAddress)
        }
        #if canImport(Metal)
        var site = EffectSite(index: effectIndex, instance: item, mark: mark, data: item.uv,
                              scale: item.params.w, pixelFormat: .invalid, origin: origin, pixelSize: size,
                              inLayer: isolated != 0, opacity: layer.opacity * item.fill.w, turn: layer.turn,
                              srgbBlend: frame.srgbBlend, backdrop: nil, fadeStops: frame.fadeStops)
        site.instanceIndex = UInt32(clamping: index)
        site.scissor = scissor
        site.format = format
        let pass = CompositorEffectPass(site: site, openGL: target, metalEncoder: nil)
        #else
        var site = EffectSite(index: effectIndex, instance: item, mark: mark, data: item.uv,
                              scale: item.params.w, origin: origin, pixelSize: size,
                              inLayer: isolated != 0, opacity: layer.opacity * item.fill.w, turn: layer.turn,
                              srgbBlend: frame.srgbBlend, fadeStops: frame.fadeStops, format: format)
        site.instanceIndex = UInt32(clamping: index)
        site.scissor = scissor
        let pass = CompositorEffectPass(site: site, openGL: target)
        #endif
        effectIndex &+= 1
        do {
            try hook(pass)
            return 1
        } catch {
            failure = error
            return 0
        }
    }
}

private func drawOpenGLEffect(_ user: UnsafeMutableRawPointer?, _ index: Int, _ framebuffer: UInt32,
                              _ backdrop: UInt32, _ width: Int32, _ height: Int32,
                              _ originX: Int32, _ originY: Int32) -> Int32 {
    guard let user else { return 0 }
    let dispatch = Unmanaged<OpenGLEffectDispatch>.fromOpaque(user).takeUnretainedValue()
    return dispatch.draw(index: index, framebuffer: framebuffer, backdrop: backdrop,
                         width: Int(width), height: Int(height), origin: SIMD2(Float(originX), Float(originY)))
}

extension PortableGLRenderer {
    /// Encode into a caller's FBO in the current context. Keep the layer
    /// stack and atlas bindings separate from the live UI submission.
    func drawScaledTargetRangeWith(_ paint: ScaledPaint, framebuffer: UInt32, format: GpuTextureFormat,
                                   load: ScaledTargetLoad, range: Range<UInt32>?,
                                   hook: CompositorEffectHook?) throws {
        guard handle != nil, !gpuTracker.isLost else { throw RenderError("Rune GL renderer is closed") }
        switch format {
        case .rgba8Unorm, .rgba8UnormSrgb, .bgra8Unorm, .bgra8UnormSrgb, .rgb10a2Unorm, .rgba16Float: break
        default: throw RenderError("Unsupported GL color attachment for scaled drawing")
        }
        let child = try scaledRenderer ?? newSubtreeRenderer()
        scaledRenderer = child
        child.setWholeFramesReason("scaled texture")
        child.setLayerPrecision(layerPrecision)
        if let padded = paint.shiftedForPad(maxDimension: gpuLimits.maxTextureDimension2D, range: range) {
            let crop = try child.scaledCrop ?? GLScaledBackdropCrop(resolve: child.resolver)
            child.scaledCrop = crop
            try crop.draw(padded: padded, original: paint, renderer: child, framebuffer: framebuffer,
                          format: format, load: load)
            return
        }
        let frame = try paint.prepareScaled(range: range, load: load)
        try child.drawCaptureFrame(frame, framebuffer: framebuffer, format: format, load: load,
                                   hook: CompositorEffectPass.hook(hook, for: range))
    }

    /// The destination is caller-owned and may change between any two passes,
    /// even if its GL name and the instance stream are equal.
    func drawCaptureFrame(_ frame: RenderFrame, framebuffer: UInt32, format: GpuTextureFormat,
                          load: ScaledTargetLoad, hook: CompositorEffectHook?) throws {
        guard let destination = handle, !gpuTracker.isLost else { throw RenderError("Rune GL renderer is closed") }
        let previous = rune_gl_draw_framebuffer(destination)
        let reason = wholeFramesReason
        if reason == nil { setWholeFramesReason("offscreen texture") }
        defer {
            setWholeFramesReason(reason)
            rune_gl_bind_draw_framebuffer(destination, previous)
        }
        rune_gl_capture_target(destination, 1, format == .rgba16Float || format == .rgb10a2Unorm ? 1 : 0, 0)
        rune_gl_capture_load(destination, load.loadsContents ? 1 : 0)
        rune_gl_bind_draw_framebuffer(destination, framebuffer)
        let dispatch = hook.map { OpenGLEffectDispatch(frame: frame, resolve: resolver, handle: destination, hook: $0) }
        if let dispatch {
            rune_gl_set_effect_hook(destination, drawOpenGLEffect, Unmanaged.passUnretained(dispatch).toOpaque())
        }
        defer {
            rune_gl_set_effect_hook(destination, nil, nil)
            rune_gl_capture_target(destination, 0, 0, 0)
            rune_gl_capture_load(destination, 0)
        }
        do { try withExtendedLifetime(dispatch) { try withSyncElementShaders { try draw(frame) } } }
        catch { throw dispatch?.failure ?? error }
        if let failure = dispatch?.failure { throw failure }
    }

    @discardableResult
    func draw<State>(_ frame: RenderFrame, compositor: AnyCompositor<State>?, runtime: Runtime<State>,
                     at time: Double, updateMilliseconds: Double = 0, frameDelta: Float? = nil,
                     activity: CompositorActivity? = nil) throws -> Int {
        #if !canImport(Metal)
        // Fence after the compositor's last command, even if it draws no UI.
        // An empty submission advances the age of any cached planes.
        defer {
            compositorImporter?.submit()
            compositorImporter?.pruneStale()
        }
        #endif
        guard let compositor else {
            let epoch = runtime.beginPaintUpload()
            defer { runtime.finishPaintUpload(epoch) }
            try draw(frame)
            return 1
        }
        guard !compositor.features.contains(.requiresMetal) else {
            throw RenderError("The app compositor requires Metal. The active rendering context is \(adapter).")
        }
        guard let handle else { throw RenderError("Rune GL renderer is closed") }
        let framebuffer = rune_gl_draw_framebuffer(handle)
        let size = (width: frame.width, height: frame.height)
        let dt = frameDelta ?? Float(max(0, time - (previousCompositorTime ?? time)))
        previousCompositorTime = time
        var failure: (any Error)?
        let policy = activity ?? frame.compositorActivity(compositor)
        compositorAllowsDamage = policy.damageOverride
        compositorEffectsUnchanged = false
        defer {
            compositorAllowsDamage = nil
            compositorEffectsUnchanged = false
            compositorEffectPass = false
        }

        var submitted = frame
        func drawUI(_ hook: CompositorEffectHook?) throws {
            let epoch = runtime.beginPaintUpload()
            defer { runtime.finishPaintUpload(epoch) }
            rune_gl_bind_draw_framebuffer(handle, framebuffer)
            // An edits callback can introduce an effect after the host made
            // its decision. Only elide hooks for the unchanged delegated UI.
            let hook = self.compositorAllowsDamage == nil ? nil : hook
            self.compositorEffectPass = hook != nil
            defer {
                self.compositorAllowsDamage = false
                self.compositorEffectPass = false
            }
            if let hook {
                let dispatch = OpenGLEffectDispatch(frame: submitted, resolve: resolver, handle: handle, hook: hook)
                rune_gl_set_effect_hook(handle, drawOpenGLEffect, Unmanaged.passUnretained(dispatch).toOpaque())
                defer { rune_gl_set_effect_hook(handle, nil, nil) }
                do { try withExtendedLifetime(dispatch) { try draw(submitted) } }
                catch { throw dispatch.failure ?? error }
            } else {
                try draw(submitted)
            }
        }

        let context = CompositorFrame(deviceKey: compositorDeviceKey, pixelSize: size, dt: dt,
                                      updateMilliseconds: updateMilliseconds, srgbBlend: frame.srgbBlend,
                                      runtime: runtime, drawUI: {
            guard failure == nil else { return }
            do { try drawUI(nil) } catch { failure = error }
        })
        context.renderFrame = frame
        context.publishPaintEdits = { [weak self] in
            submitted = $0
            if policy == .delegated { self?.compositorAllowsDamage = false }
        }
        context.openGLRenderer = self
        context.restoreDeviceCallbacksHandler = { [weak gpuTracker] in gpuTracker?.restoreDeviceCallbacks() }
        context.openGL = OpenGLCompositorTarget(framebuffer: framebuffer, pixelSize: size,
                                                resolve: resolver, backdropTexture: nil)
        context.drawUIWithEffects = { hook in try drawUI(hook) }
        context.drawScaledGL = { [self] paint, framebuffer, format, load, range, hook in
            try drawScaledTargetRangeWith(paint, framebuffer: framebuffer, format: format, load: load,
                                          range: range, hook: hook)
        }
        defer {
            if context.uiDrawCount == 0 { invalidateCompositorDamage() }
            context.endFrame()
            rune_gl_bind_draw_framebuffer(handle, framebuffer)
        }
        func submit() {
            compositor.render(frame: context)
            if !compositor.drawsOwnContent && context.uiDrawCount == 0 { context.drawUI() }
        }
        #if canImport(Metal)
        submit()
        #else
        deviceAccess.perform(submit)
        #endif
        if let failure { throw failure }
        return context.uiDrawCount
    }
}
#endif
