import Foundation
#if canImport(Metal)
import Metal
#elseif canImport(CRuneOffscreenGL)
import CRuneGL
#if os(Windows)
import CRuneWin32
#endif
#endif

/// Scoped access to the capture submission. Additional GPU work recorded in
/// beforeSubmit runs before the texture is handed back by onComplete.
public final class GpuFrameCommands {
    public let target: GpuFrameTexture
    public var device: GpuFrameDevice { target.device }
    private(set) var committed = false
    private var completed = false
    #if canImport(Metal)
    public let commandBuffer: MTLCommandBuffer
    private var answerReadback: ((CaptureError?) -> Void)?
    #elseif canImport(CRuneOffscreenGL)
    private var fence: UnsafeMutableRawPointer?
    private var pendingDirectImports: SurfaceImporter?
    private func submitDirectImports() {
        guard let importer = pendingDirectImports else { return }
        pendingDirectImports = nil
        importer.submit()
        importer.pruneStale()
    }
    public var glFramebuffer: UInt32 { target.glFramebuffer }
    public var glTexture: UInt32 { target.glTexture }
    #endif

    init(_ target: GpuFrameTexture) throws {
        self.target = target
        #if canImport(Metal)
        guard let commands = target.device.renderer.metal.commandQueue.makeCommandBuffer() else {
            throw OffscreenRenderError.capture("Cannot allocate a Metal capture command buffer")
        }
        commandBuffer = commands
        #elseif canImport(CRuneOffscreenGL)
        try target.device.renderer.context.makeCurrent()
        #endif
    }

    /// GPU callbacks run inside the same lease as the draw. A retained GL
    /// handle cannot be used to resolve functions after the callback returns.
    func withSubmissionAccess<T>(_ body: () throws -> T) throws -> T {
        guard !committed else { throw CompositorError.expiredFrame }
        #if canImport(CRuneOffscreenGL) && !canImport(Metal)
        try device.renderer.context.makeCurrent()
        return try device.renderer.gl.deviceAccess.perform(body)
        #else
        return try body()
        #endif
    }

    /// Borrow the latest published frame for direct sampling by this submission.
    /// The renderer encodes producer waits, keeps the planes live until GPU
    /// completion and releases them after an aborted callback.
    public func surfaceTexture(for surface: NativeSurface) throws -> ImportedSurface? {
        guard !committed else { throw CompositorError.expiredFrame }
        #if canImport(Metal)
        return try device.renderer.metal.importCompositorSurface(
            surface, format: target.metalTexture.pixelFormat, commandBuffer: commandBuffer
        )
        #elseif canImport(CRuneOffscreenGL)
        try device.renderer.context.makeCurrent()
        let renderer = device.renderer.gl
        guard let imported = try renderer.importCompositorSurface(surface) else { return nil }
        pendingDirectImports = renderer.compositorImporter
        return imported
        #else
        throw CompositorError.effectPassUnavailable
        #endif
    }

    func render<State>(
        _ frame: RenderFrame, into texture: GpuFrameTexture,
        compositor: AnyCompositor<State>?, runtime: Runtime<State>,
        at time: Double, dt: Float, updateMs: Double
    ) throws -> Int {
        guard !committed, texture.device === device, texture.usage.contains(.renderAttachment),
              texture.width == frame.width, texture.height == frame.height else {
            throw OffscreenRenderError.capture("Incompatible GPU frame capture target")
        }
        #if canImport(Metal)
        let metal = device.renderer.metal
        guard !metal.renderEngine.gpuLoss.isLost else {
            throw OffscreenRenderError.unavailable("Metal device lost during headless capture")
        }
        try MetalTextureLimits.validate(frame, viewport: nil, on: metal.device)
        return try metal.withSyncElementShaders {
            if let compositor {
                return try metal.encodeCompositor(compositor, frame: frame, into: texture.metalTexture,
                                                  commandBuffer: commandBuffer, runtime: runtime,
                                                  dt: dt, updateMilliseconds: updateMs)
            }
            try metal.encodeUI(frame: frame, into: texture.metalTexture, commandBuffer: commandBuffer).get()
            return 1
        }
        #elseif canImport(CRuneOffscreenGL)
        let gl = device.renderer.gl
        try device.renderer.context.makeCurrent()
        guard let handle = gl.handle else { throw OffscreenRenderError.capture("GL capture renderer is closed") }
        let previous = rune_gl_draw_framebuffer(handle)
        rune_gl_pass_bind_target(device.pass, texture.target)
        let wide = GpuCapturePlan.isHighDepth(texture.format)
        rune_gl_capture_target(handle, 1, wide ? 1 : 0, 0)
        defer {
            rune_gl_capture_target(handle, 0, 0, 0)
            rune_gl_bind_draw_framebuffer(handle, previous)
        }
        return try gl.withSyncElementShaders {
            try gl.draw(frame, compositor: compositor, runtime: runtime, at: time, updateMilliseconds: updateMs,
                        frameDelta: dt)
        }
        #else
        throw OffscreenRenderError.unavailable("This platform has no capture texture backend")
        #endif
    }

    /// Snapshot the compositor result before headless input hints and
    /// display transforms. Commands without capture requests stay asynchronous.
    func captureFrame<State>(_ runtime: Runtime<State>, from texture: GpuFrameTexture, srgbBlend: Bool) {
        guard runtime.hasPendingFrameCaptures else { return }
        guard texture.usage.contains(.copySrc) else {
            runtime.failPendingFrameCaptures(.unsupportedSurface)
            return
        }
        #if canImport(Metal)
        let requests = runtime.takeFrameCaptures()
        let batch = MetalFrameCaptureBatch.encodeData(
            commandBuffer: commandBuffer, texture: texture.metalTexture, scale: max(runtime.pixelScale, 0.5),
            srgbBlend: srgbBlend, requests: requests
        ) { id, result in runtime.answerCapturedData(id: id, result: result) }
        guard let batch else { return }
        let previous = answerReadback
        answerReadback = { [weak runtime] failure in
            previous?(failure)
            guard let runtime else { return }
            if let failure {
                for id in batch.ids { runtime.answerCapturedData(id: id, result: .failure(failure)) }
            } else {
                for (id, result) in batch.decodeData() { runtime.answerCapturedData(id: id, result: result) }
            }
        }
        #elseif canImport(CRuneOffscreenGL)
        guard let format = CaptureFormat(textureFormat: texture.format) else {
            runtime.failPendingFrameCaptures(.unsupportedFormat)
            return
        }
        do {
            runtime.answerFrameReadback(try texture.readRaw(), width: texture.width, height: texture.height,
                                        format: format, srgbBlend: srgbBlend)
        } catch {
            runtime.failPendingFrameCaptures(.failed(String(describing: error)))
        }
        #else
        runtime.failPendingFrameCaptures(.unsupportedSurface)
        #endif
    }

    /// Upload a resolved shutter exposure. The caller supplies top-down
    /// native-format texels, including little-endian half-floats.
    func upload(_ bytes: [UInt8], into texture: GpuFrameTexture) throws {
        let width = texture.width, height = texture.height
        let row = width * (texture.format == .rgba16Float ? 8 : 4)
        guard !committed, texture.device === device, texture.usage.contains(.copyDst),
              bytes.count == row * height else {
            throw OffscreenRenderError.capture("Incompatible GPU capture upload")
        }
        #if canImport(Metal)
        let padded = (row + 255) & ~255
        guard let staging = device.metalDevice.makeBuffer(length: padded * height, options: .storageModeShared),
              let blit = commandBuffer.makeRuneBlitCommandEncoder() else {
            throw OffscreenRenderError.capture("Cannot allocate a Metal capture upload buffer")
        }
        bytes.withUnsafeBytes { source in
            for y in 0..<height {
                staging.contents().advanced(by: y * padded).copyMemory(
                    from: source.baseAddress!.advanced(by: y * row), byteCount: row
                )
            }
        }
        blit.copy(from: staging, sourceOffset: 0, sourceBytesPerRow: padded, sourceBytesPerImage: padded * height,
                  sourceSize: MTLSize(width: width, height: height, depth: 1), to: texture.metalTexture,
                  destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        blit.endEncoding()
        #elseif canImport(CRuneOffscreenGL)
        try device.renderer.context.makeCurrent()
        var error = [CChar](repeating: 0, count: 512)
        func write(_ data: UnsafeRawBufferPointer) throws {
            let format = GpuFrameTexture.glFormat(texture.format)
            guard rune_gl_pass_update_texture(device.pass, texture.glTexture, format, Int32(width), Int32(height),
                                             data.baseAddress, &error, 512) != 0 else {
                throw GpuFrameDevice.glError(error)
            }
        }
        if texture.format == .rgba16Float {
            var floats = [Float](repeating: 0, count: width * height * 4)
            for y in 0..<height {
                let source = (height - 1 - y) * row
                for x in 0..<(width * 4) {
                    floats[y * width * 4 + x] = f16BitsToF32(CapturePixels.read16(bytes, source + 2 * x))
                }
            }
            try floats.withUnsafeBytes(write)
        } else {
            var packed = bytes
            for y in 0..<(height / 2) {
                let other = (height - 1 - y) * row
                for x in 0..<row { packed.swapAt(y * row + x, other + x) }
            }
            if texture.format == .bgra8Unorm || texture.format == .bgra8UnormSrgb {
                for i in stride(from: 0, to: packed.count, by: 4) { packed.swapAt(i, i + 2) }
            }
            try packed.withUnsafeBytes(write)
        }
        #else
        throw OffscreenRenderError.unavailable("This platform has no capture texture backend")
        #endif
    }

    func commit() throws {
        guard !committed else { throw OffscreenRenderError.capture("GPU capture already submitted") }
        #if canImport(Metal)
        device.renderer.metal.renderEngine.gpuLoss.attach(to: commandBuffer)
        FrameStageEmitter.withStage(.submit) { commandBuffer.commit() }
        committed = true
        if let reply = answerReadback {
            answerReadback = nil
            commandBuffer.waitUntilCompleted()
            if device.renderer.metal.renderEngine.gpuLoss.isLost { reply(.deviceLost) }
            else if let error = commandBuffer.error { reply(.failed(String(describing: error))) }
            else { reply(nil) }
        }
        #elseif canImport(CRuneOffscreenGL)
        try device.renderer.context.makeCurrent()
        submitDirectImports()
        guard let handle = device.renderer.gl.handle,
              let next = FrameStageEmitter.withStage(.submit, { rune_gl_submit_fence(handle) }) else {
            throw OffscreenRenderError.capture("Cannot submit a GPU capture fence")
        }
        fence = next
        committed = true
        #else
        throw OffscreenRenderError.unavailable("This platform has no capture texture backend")
        #endif
    }

    @discardableResult
    func complete(wait: Bool) throws -> Bool {
        if completed { return true }
        guard committed else { throw OffscreenRenderError.capture("GPU capture was never submitted") }
        #if canImport(Metal)
        if wait { commandBuffer.waitUntilCompleted() }
        if let error = commandBuffer.error { throw error }
        if commandBuffer.status != .completed {
            guard !wait else { throw OffscreenRenderError.capture("A Metal capture failed before completion") }
            return false
        }
        #elseif canImport(CRuneOffscreenGL)
        try device.renderer.context.makeCurrent()
        guard let handle = device.renderer.gl.handle, let fence else {
            throw OffscreenRenderError.capture("GL capture fence is missing")
        }
        let result = rune_gl_surface_wait(handle, fence, wait ? 1 : 0)
        if result == 0, !wait { return false }
        rune_gl_surface_fence_free(handle, fence)
        self.fence = nil
        guard result == 1 else { throw OffscreenRenderError.capture("A GL capture failed before completion") }
        #if os(Linux)
        if device.renderer.gl.needsSurfaceCompletionPoll { _ = device.renderer.gl.pollSurfaceCompletions() }
        #elseif os(Windows)
        rune_win_gl_completion_poll_current()
        #endif
        #endif
        completed = true
        return true
    }

    #if canImport(Metal)
    deinit { answerReadback?(.failed("capture command buffer was not submitted")) }
    #elseif canImport(CRuneOffscreenGL)
    deinit {
        guard fence != nil || pendingDirectImports != nil, let handle = device.renderer.gl.handle else { return }
        do {
            try device.renderer.context.makeCurrent()
            submitDirectImports()
            if let fence { rune_gl_surface_fence_free(handle, fence) }
        } catch {
            // A lost context invalidates its fences.
        }
    }
    #endif
}
