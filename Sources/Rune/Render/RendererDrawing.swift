// crates/rune/src/render/facade/mod.rs
#if canImport(Metal)
import Metal
#endif

/// The optional backdrop phase runs after the preceding content was copied and
/// before the slot's draw phase. On Metal no render encoder is open in that phase.
/// On GL the backdrop is available as the pass's read-only backdropTexture.
public enum RendererEffectPhase {
    case backdrop(GpuFrameCommands, CompositorEffectPass)
    case draw(CompositorEffectPass)

    static func hook(_ hook: RendererBackdropHook?, for range: Range<UInt32>?) -> RendererBackdropHook? {
        guard let hook, let start = range?.lowerBound, start != 0 else { return hook }
        return { phase in
            switch phase {
            case let .backdrop(commands, pass): try hook(.backdrop(commands, pass.offsettingInstance(by: start)))
            case let .draw(pass): try hook(.draw(pass.offsettingInstance(by: start)))
            }
        }
    }
}

public typealias RendererBackdropHook = (RendererEffectPhase) throws -> Void

extension OffscreenGPURenderer {
    /// Draw the entire prepared stream with its authored clear color, optionally
    /// overriding that color for this submission.
    @discardableResult
    public func draw(into target: Offscreen, clear: SIMD4<Float>? = nil,
                     withEffects hook: CompositorEffectHook? = nil) throws -> OffscreenSubmission {
        try drawTargetRangeWith(into: target, load: .clear(clear ?? preparation.frame?.clearColor ?? .zero),
                                withEffects: hook)
    }

    @discardableResult
    public func drawOver(into target: Offscreen, withEffects hook: CompositorEffectHook? = nil) throws -> OffscreenSubmission {
        try drawTargetRangeWith(into: target, load: .load, withEffects: hook)
    }

    @discardableResult
    public func drawRange(
        _ range: Range<UInt32>, into target: Offscreen, load: ScaledTargetLoad = .load,
        withEffects hook: CompositorEffectHook? = nil
    ) throws -> OffscreenSubmission {
        try drawTargetRangeWith(into: target, load: load, range: range, withEffects: hook)
    }

    @discardableResult
    public func drawWithBackdrop(
        into target: Offscreen, load: ScaledTargetLoad = .clear(.zero),
        range: Range<UInt32>? = nil, hook: @escaping RendererBackdropHook
    ) throws -> OffscreenSubmission {
        try drawTargetRangeWith(into: target, load: load, range: range, backdropHook: hook)
    }

    /// Select a complete painter range, preserving its effect, filter and
    /// surface indices. Readback and caller work join the same GPU submission.
    @discardableResult
    public func drawTargetRangeWith(
        into target: Offscreen, load: ScaledTargetLoad,
        range: Range<UInt32>? = nil, withEffects hook: CompositorEffectHook? = nil,
        backdropHook: RendererBackdropHook? = nil, beforeSubmit: (GpuFrameCommands) -> Void = { _ in }
    ) throws -> OffscreenSubmission {
        guard let prepared = preparation.frame else {
            throw OffscreenRenderError.capture("Prepare a frame before drawing")
        }
        guard target.texture.device.renderer === self else {
            throw OffscreenRenderError.capture("Render target belongs to another device")
        }
        let paint = ScaledPaint(frame: prepared, scale: 1)
        try paint.checkTarget(width: target.width, height: target.height)
        var frame = prepared
        if let range, range != paint.instanceRange() {
            frame = try paint.prepareScaled(range: range, load: load)
        } else {
            switch load {
            case .load: frame.clearColor = .zero
            case .clear(let color): frame.clearColor = color
            }
        }
        #if canImport(Metal) || canImport(CRuneOffscreenGL)
        let hook = CompositorEffectPass.hook(hook, for: range)
        let backdropHook = RendererEffectPhase.hook(backdropHook, for: range)
        let commands = try GpuFrameCommands(target.texture)
        #if canImport(Metal)
        let images = metal.uploader.directImages
        #else
        let images = gl.imageUploads
        #endif
        if let publication = preparation.usesCurrentImages ? images.current : preparation.images {
            try images.withBinding(publication) {
                try encodePrepared(images.bindingFrame(frame), into: commands, load: load,
                                   hook: hook, backdrop: backdropHook)
            }
        } else {
            try encodePrepared(frame, into: commands, load: load, hook: hook, backdrop: backdropHook)
        }
        try target.copy(commands)
        try commands.withSubmissionAccess { beforeSubmit(commands) }
        try commands.commit()
        return OffscreenSubmission(commands: commands)
        #else
        throw OffscreenRenderError.unavailable("No offscreen command encoder on this platform")
        #endif
    }

    #if canImport(Metal)
    private func encodePrepared(
        _ frame: RenderFrame, into commands: GpuFrameCommands, load: ScaledTargetLoad,
        hook: CompositorEffectHook?, backdrop: RendererBackdropHook?
    ) throws {
        let target = commands.target.metalTexture
        let surfaces = metal.acquireSurfaceRenderer(frame.surfaces, pixelFormat: target.pixelFormat, synchronous: true)
        var failure: (any Error)?
        var effect: EffectBackdropHook?
        if hook != nil || backdrop != nil {
            effect = { phase, site in
                guard failure == nil else { return }
                do {
                    switch phase {
                    case .backdrop:
                        try backdrop?(.backdrop(commands, CompositorEffectPass(site: site, openGL: nil, metalEncoder: nil)))
                    case let .draw(encoder):
                        let pass = CompositorEffectPass(site: site, openGL: nil, metalEncoder: encoder)
                        try backdrop?(.draw(pass))
                        try hook?(pass)
                    }
                } catch { failure = error }
            }
        }
        try MetalTextureLimits.validate(frame, viewport: nil, on: metal.device)
        try metal.withSyncElementShaders {
            try metal.renderEngine.draw(frame: frame, into: target, commandBuffer: commands.commandBuffer,
                                        surfaceRenderer: surfaces, hook: nil, backdropHook: effect,
                                        loadExisting: load.loadsContents).get()
        }
        if let failure { throw failure }
    }
    #elseif canImport(CRuneOffscreenGL)
    private func encodePrepared(
        _ frame: RenderFrame, into commands: GpuFrameCommands, load: ScaledTargetLoad,
        hook: CompositorEffectHook?, backdrop: RendererBackdropHook?
    ) throws {
        var effect = hook
        if let backdrop {
            effect = { pass in
                if pass.openGL?.backdropTexture != nil { try backdrop(.backdrop(commands, pass)) }
                try backdrop(.draw(pass))
                try hook?(pass)
            }
        }
        try gl.drawCaptureFrame(frame, framebuffer: commands.glFramebuffer, format: commands.target.format,
                                load: load, hook: effect)
    }
    #endif
}
