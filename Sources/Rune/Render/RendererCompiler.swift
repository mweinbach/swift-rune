// crates/rune/src/render/facade/damage_pose.rs
import Foundation
#if canImport(Metal)
import Metal
#endif

extension RenderShaders {
    /// Specialize the vertex growth rules and the early composite path together.
    /// The fragment layer branch precedes the other primitive dispatch.
    static func pinnedClassicMSL(_ slot: PinnedPipelineSlot) throws -> String {
        let marker = "float kind = i.params.y;"
        let layer = "if (i.params.y > 7.5 && i.params.y < 8.5)"
        let source = shaderMSL
        guard source.contains(marker), source.contains(layer) else {
            throw OffscreenRenderError.capture("Pinned Metal shader marker moved")
        }
        return source
            .replacingOccurrences(of: marker, with: "const float kind = \(slot.kind.rawValue).0;")
            .replacingOccurrences(of: layer, with: slot == .layer ? "if (true)" : "if (false)")
    }
}

extension OffscreenGPURenderer {
    /// Use a handle inside a submission callback. OpenGL's worker-thread
    /// safety is enforced by the current device lease and context.
    public func gpuHandle() -> GpuHandle? {
        #if canImport(Metal)
        return metal.gpuHandle()
        #elseif canImport(CRuneOffscreenGL)
        guard gl.handle != nil, !gl.gpuTracker.isLostOrTerminalFailed else { return nil }
        return gl.deviceAccess.handle
        #else
        return nil
        #endif
    }

    public func restoreDeviceCallbacks() {
        #if canImport(Metal)
        metal.gpuTracker.restoreDeviceCallbacks()
        #elseif canImport(CRuneOffscreenGL)
        gl.gpuTracker.restoreDeviceCallbacks()
        #endif
    }

    public var isHostLostOrTerminalFailed: Bool {
        #if canImport(Metal)
        metal.gpuTracker.isLostOrTerminalFailed
        #elseif canImport(CRuneOffscreenGL)
        gl.gpuTracker.isLostOrTerminalFailed
        #else
        true
        #endif
    }

    /// Keep text masks and image shadows shared with the outgoing CPU painter
    /// until a successful GPU present commits the handover.
    public func setRetainCPUForHandover(_ enabled: Bool) {
        #if canImport(Metal)
        metal.setRetainCPUForHandover(enabled)
        #elseif canImport(CRuneOffscreenGL)
        gl.setRetainCPUForHandover(enabled)
        #endif
    }

    public var retainCPUForHandover: Bool {
        #if canImport(Metal)
        metal.retainCPUForHandover
        #elseif canImport(CRuneOffscreenGL)
        gl.retainCPUForHandover
        #else
        false
        #endif
    }

    /// Apply this device's actual outline capability and row bound to a
    /// caller-owned atlas without requesting compilation on the hot path.
    public func attachText(_ atlas: GlyphAtlas) {
        #if canImport(Metal)
        metal.attachText(atlas)
        #elseif canImport(CRuneOffscreenGL)
        gl.attachText(atlas)
        #else
        CpuBoot.attachText(atlas)
        #endif
    }

    public var isWindfoil: Bool {
        #if canImport(Metal)
        metal.renderEngine.outlineText.installed
        #elseif canImport(CRuneOffscreenGL)
        gl.isWindfoil
        #else
        false
        #endif
    }

    /// Build the subpixel variant synchronously, including on a renderer
    /// that normally dispatches the expensive compiler work asynchronously.
    public func compileSubpixelNow() throws {
        #if canImport(Metal)
        let pixelFormat = try GpuFrameTexture.metalFormat(format)
        let ready = metal.withSyncElementShaders {
            metal.renderEngine.outlineSupport(format: pixelFormat, lcd: true)
        }
        guard ready.lcd else { throw OffscreenRenderError.unavailable("Metal subpixel text is unavailable") }
        #elseif canImport(CRuneOffscreenGL)
        try context.makeCurrent()
        guard gl.prepareOutlineText(lcd: true).lcd else {
            throw OffscreenRenderError.unavailable(gl.outlineDiagnostic ?? "OpenGL subpixel text is unavailable")
        }
        #else
        throw OffscreenRenderError.unavailable("No hardware text shader backend")
        #endif
    }

    /// Compile a single specialization from source for shader diagnostics.
    /// The compiled default shader remains usable after a failed build.
    /// Prepare a specialized atlas pipeline synchronously on the owning
    /// device. A false result leaves ordinary glyph rendering available.
    @discardableResult
    public func makeCompactGlyphLCD() -> Bool { prepareGlyphLCD(compact: true) }

    @discardableResult
    public func makeGlyphLCDAtlas() -> Bool { prepareGlyphLCD(compact: false) }

    private func prepareGlyphLCD(compact: Bool) -> Bool {
        #if canImport(Metal)
        guard let format = try? GpuFrameTexture.metalFormat(format) else { return false }
        return metal.renderEngine.prepareGlyphLCD(format: format, compact: compact)
        #elseif canImport(CRuneOffscreenGL)
        guard let handle = gl.handle, !gl.gpuTracker.isLostOrTerminalFailed else { return false }
        do {
            try context.makeCurrent()
            try gl.prepareFrameProgram()
            return gl.compactGlyphs.prepareLCD(handle: handle, compact: compact, shaderSource: gl.shaderSource)
        } catch { return false }
        #else
        return false
        #endif
    }

    #if canImport(CRuneOffscreenGL) && !canImport(Metal)
    /// Explicitly prepare the two rectangle variants independent of the
    /// general rectangle pin. The backend still checks each run for eligibility.
    @discardableResult
    public func makeRectOpaque() -> Bool { prepareRect(.rectOpaque) }

    @discardableResult
    public func makeRectFast() -> Bool { prepareRect(.rectFast) }

    private func prepareRect(_ slot: PinnedPipelineSlot) -> Bool {
        guard gl.handle != nil, !gl.gpuTracker.isLostOrTerminalFailed else { return false }
        do {
            try context.makeCurrent()
            try gl.prepareFrameProgram()
            gl.preparePinned(slot.mask)
            return gl.pinnedPrograms.ready.contains(slot.mask)
        } catch { return false }
    }
    #endif

    public func compilePinnedNow(_ kind: UInt32) throws {
        let classicSlots = PinnedPipelineSlot.windows
        guard let slot = classicSlots.first(where: { UInt32($0.kind.rawValue) == kind }) else {
            throw OffscreenRenderError.capture("Unsupported pinned primitive kind \(kind)")
        }
        #if canImport(Metal)
        if slot == .layer {
            let pins = try RenderFrameEngine.compileLayerPins(device: metal.device)
            metal.renderEngine.pinnedLayerPipelines = pins
            metal.invalidateDamage()
            return
        }
        let specialized = try RenderShaders.pinnedClassicMSL(slot)
        let module = try MetalShaderVersion.makeLibrary(source: specialized, on: metal.device)
        guard let vertex = module.makeFunction(name: "vs"), let fragment = module.makeFunction(name: "fs") else {
            throw OffscreenRenderError.capture("Pinned Metal shader entry points unavailable")
        }
        _ = try RenderFrameEngine.makePipeline(
            device: metal.device, vert: vertex, frag: fragment,
            format: GpuFrameTexture.metalFormat(format), additive: false
        )
        #elseif canImport(CRuneOffscreenGL)
        try context.makeCurrent()
        try gl.prepareFrameProgram()
        gl.preparePinned(slot.mask)
        guard gl.pinnedPrograms.ready.contains(slot.mask) else {
            throw OffscreenRenderError.capture(gl.pinnedPrograms.errors[slot] ?? "Pinned OpenGL shader unavailable")
        }
        #else
        throw OffscreenRenderError.unavailable("No hardware shader backend")
        #endif
    }

    public func trimUploads() {
        #if canImport(Metal)
        metal.trimUploads()
        #elseif canImport(CRuneOffscreenGL)
        guard (try? context.makeCurrent()) != nil else { return }
        gl.trimUploads()
        #endif
    }

    #if canImport(Metal)
    public func setPreferBackdropBlit(_ enabled: Bool) {
        metal.setPreferBackdropBlit(enabled)
    }

    public var hasOversizedUploadsInFlight: Bool {
        metal.uploader.hasOversizedUploadsInFlight
    }
    #endif
}

extension OutlineSupport {
    func forHandover(_ retainingCPU: Bool) -> Self {
        retainingCPU && drawsOutlines ? .masksOnly : self
    }
}
