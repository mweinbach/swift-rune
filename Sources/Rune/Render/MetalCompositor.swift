#if canImport(Metal) && canImport(QuartzCore)
import Metal
import QuartzCore

extension MetalRenderer {
    /// Returns the UI draw count after submission, including zero for a compositor drawing its own content.
    /// A window host passes `hostsCaptures` to answer `Tx.captureFrame*` from the drawable (`a06ef8f49`).
    func present<State>(frame: RenderFrame, drawable: CAMetalDrawable, compositor: AnyCompositor<State>?,
                        runtime: Runtime<State>, dt: Float, updateMilliseconds: Double, synchronized: Bool,
                        hostsCaptures: Bool = false, waitForGPU: Bool = false,
                        firstFrame: Bool = false, activity: CompositorActivity? = nil) -> Int? {
        let policy = activity ?? frame.compositorActivity(compositor)
        let frame = runtime.frameForTarget(frame, width: drawable.texture.width, height: drawable.texture.height)
        let epoch = runtime.beginPaintUpload()
        defer { runtime.finishPaintUpload(epoch) }
        if let error = renderEngine.selectCache(for: frame, viewport: (drawable.texture.width, drawable.texture.height)) {
            RuneStandardIO.error("Could not present Rune frame: \(error)\n")
            return nil
        }
        if synchronized {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
        }
        defer { if synchronized { CATransaction.commit() } }
        let captures = hostsCaptures && FrameCaptureHosting.host(runtime) ? takeHostedFrameCaptures(runtime) : []
        guard compositor != nil || !captures.isEmpty || waitForGPU || firstFrame else {
            if case let .failure(error) = draw(frame: frame, to: drawable, synchronized: synchronized) {
                RuneStandardIO.error("Could not present Rune frame: \(error)\n")
                return nil
            }
            runtime.recordPresentedDamage(presentedDamageRects())
            return 1
        }
        guard let buffer = commandQueue.makeCommandBuffer() else {
            failHostedFrameCaptures(captures, runtime: runtime, .failed("cannot create a command buffer"))
            return nil
        }
        let count: Int
        do {
            if let compositor {
                count = try encodeCompositor(compositor, frame: frame, into: drawable.texture, commandBuffer: buffer,
                                             runtime: runtime, dt: dt, updateMilliseconds: updateMilliseconds, activity: policy)
            } else {
                if case let .failure(error) = encodeUI(frame: frame, into: drawable.texture, commandBuffer: buffer,
                                                       automaticDamage: true) {
                    throw error
                }
                count = 1
            }
        } catch {
            failHostedFrameCaptures(captures, runtime: runtime, .failed("\(error)"))
            RuneStandardIO.error("Could not present Rune frame: \(error)\n")
            return nil
        }
        renderEngine.gpuLoss.attach(to: buffer)
        renderEngine.warmAfterPresentation(buffer)
        resolveGpuTimer(buffer)
        if firstFrame && !waitForGPU {
            buffer.addCompletedHandler { completed in
                if completed.status == .completed { LaunchMarks.mark("frame.first.gpu_done") }
            }
        }
        encodeHostedFrameCaptures(captures, runtime: runtime, texture: drawable.texture, commandBuffer: buffer)
        if synchronized {
            buffer.commit()
            buffer.waitUntilScheduled()
            drawable.present()
        } else {
            buffer.present(drawable)
            buffer.commit()
        }
        if waitForGPU {
            // A hidden launcher will be ordered in with these exact pixels.
            // Wait on the submitted command, including any custom compositor.
            buffer.waitUntilCompleted()
            guard buffer.status == .completed else { return nil }
            if firstFrame { LaunchMarks.mark("frame.first.gpu_done") }
        }
        runtime.recordPresentedDamage(policy.presentedDamage(presentedDamageRects()))
        GpuEvents.presented()
        return count
    }

    /// Encodes a custom compositor into a window drawable or an offscreen capture texture.
    func encodeCompositor<State>(_ compositor: AnyCompositor<State>, frame: RenderFrame,
                                 into texture: MTLTexture, commandBuffer: MTLCommandBuffer,
                                 runtime: Runtime<State>, dt: Float, updateMilliseconds: Double,
                                 activity: CompositorActivity? = nil) throws -> Int {
        let frame = runtime.frameForTarget(frame, width: texture.width, height: texture.height)
        var drawError: (any Error)?
        // Arm each native or offscreen compositor once. A second UI draw in
        // the same callback already has caller-owned pixels under it.
        let policy = activity ?? frame.compositorActivity(compositor)
        armForCompositor(policy == .partial)
        var delegated = policy == .delegated
        var firstUI = true
        var plannedDefaultUI = false
        var submitted = frame
        let viewport = (texture.width, texture.height)
        renderEngine.preparedDefaultUI.clear()
        defer { renderEngine.preparedDefaultUI.clear() }

        // Plan damage against the previous upload before replacing its shadow.
        // Pose ticks and GPU mask fills retain their command-buffer preparation.
        if delegated, !isDamageArmed, gpuPose.staged == nil, gpuPose.armed == nil,
           frame.instanceStream != nil, frame.surfaces.isEmpty, frame.maskFills == nil,
           frame.glyphPageFills.isEmpty, !renderEngine.gpuLoss.isLostOrTerminalFailed,
           renderEngine.springBindings == nil {
            renderEngine.selectLayerStorage(surface: texture.pixelFormat, srgbBlend: frame.srgbBlend)
            renderEngine.armAutomaticDamage(frame: frame, target: texture)
            plannedDefaultUI = true
            if isDamageArmed {
                let epoch = runtime.beginPaintUpload()
                defer { runtime.finishPaintUpload(epoch) }
                do {
                    try prepare(frame: frame, viewport: viewport).get()
                    renderEngine.rememberDefaultUI(frame, viewport: viewport)
                } catch {
                    disarmDamage()
                    renderEngine.endAutomaticDamage()
                    throw error
                }
            }
        }
        func drawUI(hook: EffectHook? = nil, backdrop: EffectBackdropHook? = nil) {
            guard drawError == nil else { return }
            let epoch = runtime.beginPaintUpload()
            defer {
                runtime.finishPaintUpload(epoch)
                firstUI = false
            }
            if hook != nil || backdrop != nil || !firstUI { renderEngine.preparedDefaultUI.clear() }
            if case let .failure(error) = encodeUI(frame: submitted, into: texture, commandBuffer: commandBuffer,
                                                    hook: delegated ? nil : hook,
                                                    backdropHook: delegated ? nil : backdrop,
                                                    automaticDamage: firstUI && !plannedDefaultUI && (delegated || policy == .partial)) {
                drawError = error
            }
        }
        let context = CompositorFrame(
            deviceKey: self.deviceKey, pixelSize: (texture.width, texture.height),
            dt: dt, updateMilliseconds: updateMilliseconds, srgbBlend: frame.srgbBlend, runtime: runtime,
            device: device, commandQueue: commandQueue, commandBuffer: commandBuffer, targetTexture: texture,
            pixelFormat: texture.pixelFormat, renderer: self,
            drawUI: { drawUI() }
        )
        context.renderFrame = frame
        context.publishPaintEdits = { [weak self] in
            submitted = $0
            self?.renderEngine.preparedDefaultUI.clear()
            if delegated {
                self?.disarmDamage()
                self?.renderEngine.endAutomaticDamage()
                delegated = false
            }
        }
        context.restoreDeviceCallbacksHandler = { [weak gpuTracker] in gpuTracker?.restoreDeviceCallbacks() }
        context.installMetalEffects { hook in
            drawUI(hook: hook)
        }
        context.drawMetalWithBackdrop = { hook in
            drawUI(backdrop: hook)
        }
        defer {
            if firstUI {
                if delegated { disarmDamage() }
                renderEngine.endAutomaticDamage()
            }
            context.endFrame()
        }
        compositor.render(frame: context)
        if !compositor.drawsOwnContent && context.uiDrawCount == 0 { context.drawUI() }
        if let drawError { throw drawError }
        return context.uiDrawCount
    }
}

extension FrameReports {
    func presented(_ frame: RenderFrame, at time: Double, started: Double, updateMs: Double, drawCount: Int,
                   committed: Bool, runtime: Runtime<State>, compositor: AnyCompositor<State>?,
                   target: Double?, refreshHz: Double?, submitted: Double = CACurrentMediaTime()) {
        if needsRecord {
            let total = (submitted - started) * 1000
            record(FrameEncoded(outcome: .drawn, frameMs: total, updateMs: updateMs, encodeMs: max(0, total - updateMs),
                                committed: committed, primitives: frame.instances.count,
                                glyphs: frame.instances.reduce(0) { $0 + ($1.params.y == KIND_GLYPH ? 1 : 0) },
                                animating: runtime.isAnimating, compositorAnimating: compositor?.isAnimating ?? false,
                                drawCount: drawCount, compositorSummary: compositor?.summary(), at: submitted,
                                presentsAt: target, started: started, refreshHz: refreshHz, presentReturned: submitted))
            if hasPendingDrawn(at: time) {
                _ = runtime.updateIf(at: time) { state, tx in flush(state: &state, tx: &tx, at: time) }
            }
        }
        inspect(runtime)
    }
}
#endif
