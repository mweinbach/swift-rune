import Foundation
import RuneRef
#if canImport(Metal)
import Metal
#endif

/// Default offscreen target format (`rgba8Unorm`), matching Rune's default sRGB-encoded blending
/// (`crates/rune/src/render/offscreen.rs`, `#2129`).
public let OFFSCREEN_FORMAT: GpuTextureFormat = .rgba8Unorm

/// Linear-light offscreen target format (`rgba8UnormSrgb`), where the GPU encodes linear
/// premultiplied fragments to sRGB on write (`crates/rune/src/render/offscreen.rs`, `#2129`).
public let OFFSCREEN_FORMAT_LINEAR: GpuTextureFormat = .rgba8UnormSrgb

/// Wide-color / extended-range linear sRGB target format (`rgba16Float`, `#2684`).
public let OFFSCREEN_FORMAT_WIDE_COLOR: GpuTextureFormat = .rgba16Float

/// Sub-rect viewport geometry clamped safely to `(targetWidth, targetHeight)` (`render/mod.rs`).
public struct ClampedSubrectViewport: Sendable, Equatable {
    public var x: Float
    public var y: Float
    public var width: Float
    public var height: Float

    public static func clamp(
        originX: Float,
        originY: Float,
        width: Float,
        height: Float,
        targetWidth: Int,
        targetHeight: Int
    ) -> ClampedSubrectViewport? {
        let tw = Float(max(0, targetWidth))
        let th = Float(max(0, targetHeight))
        guard tw > 0, th > 0, width > 0, height > 0 else { return nil }
        let x0 = min(max(originX, 0), tw)
        let y0 = min(max(originY, 0), th)
        let x1 = min(max(originX + width, x0), tw)
        let y1 = min(max(originY + height, y0), th)
        let w = x1 - x0
        let h = y1 - y0
        guard w > 0, h > 0 else { return nil }
        return ClampedSubrectViewport(x: x0, y: y0, width: w, height: h)
    }
}

enum OffscreenRenderError: Error, CustomStringConvertible {
    case unavailable(String)
    case capture(String)

    var description: String {
        switch self {
        case let .unavailable(message), let .capture(message): return message
        }
    }
}

/// Synchronous GPU frame capture through the host's Metal or GL driver.
/// Create, render, and release on the same thread. On GL, release nested renderers in reverse creation order.
public final class OffscreenGPURenderer {
    public let adapter: DisplayGpuAdapter
    public let deviceKey: DeviceKey
    let preparation = RendererPreparation()
    #if canImport(Metal)
    let metal: MetalRenderer
    private var submissionTarget: MTLTexture?
    #elseif canImport(CRuneOffscreenGL)
    let context: OffscreenGLContext
    let gl: PortableGLRenderer
    #endif

    public init(reportAdapter: Bool = false) throws {
        #if canImport(Metal)
        do {
            metal = try MetalRenderer.makeOnAvailableAdapter(presented: false)
        } catch MetalRenderer.RendererError.metalUnavailable {
            throw OffscreenRenderError.unavailable("No Metal device is available for frame capture")
        }
        deviceKey = metal.deviceKey
        adapter = DisplayGpuAdapter(backend: .metal, device: metal.device.name)
        adapter.reportIfRequested()
        #elseif canImport(CRuneOffscreenGL)
        let context = try OffscreenGLContext()
        do {
            gl = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES)
            gl.setLayerPrecision(.highPrecision)
        } catch {
            context.close()
            throw error
        }
        self.context = context
        deviceKey = gl.compositorDeviceKey
        adapter = gl.adapter
        #else
        throw OffscreenRenderError.unavailable("This platform has no offscreen GPU renderer")
        #endif
        #if canImport(Metal) || canImport(CRuneOffscreenGL)
        if reportAdapter && ProcessInfo.processInfo.environment["RUNE_GPU_INFO"] != "1" {
            RuneStandardIO.error("Rune GPU: \(adapter)\n")
        }
        #endif
    }

    #if canImport(Metal)
    /// Renders headless frames directly on an app-owned device (`App::with_gpu` for `--snap`,
    /// `--tree`, `--script`; `e698c68d8`). Fails when the device was already lost.
    public init(gpu: ExternalGpu, reportAdapter: Bool = false) throws {
        guard !gpu.isLost else {
            throw OffscreenRenderError.unavailable("The provided GPU device was lost before rendering")
        }
        metal = try MetalRenderer(gpu: gpu)
        deviceKey = metal.deviceKey
        adapter = DisplayGpuAdapter(backend: .metal, device: gpu.device.name)
        adapter.reportIfRequested()
        if reportAdapter && ProcessInfo.processInfo.environment["RUNE_GPU_INFO"] != "1" {
            RuneStandardIO.error("Rune GPU: \(adapter)\n")
        }
    }
    #endif

    static func selected(for args: ToolingArgs) throws -> OffscreenGPURenderer? {
        let report = ProcessInfo.processInfo.environment["RUNE_GPU_INFO"] == "1"
        let needsGPU = args.requireGPU || args.cpuBootDirectory != nil
        if args.forceCPU && !needsGPU {
            if report { RuneStandardIO.error("Rune CPU: reference renderer selected\n") }
            return nil
        }
        #if canImport(Metal)
        // `App.withGpu`: a headless run renders on the app's device; a lost one fails the run.
        if let gpu = HeadlessExternalGpu.current {
            return try OffscreenGPURenderer(gpu: gpu, reportAdapter: args.requireGPU)
        }
        #endif
        do {
            return try OffscreenGPURenderer(reportAdapter: args.requireGPU)
        } catch OffscreenRenderError.unavailable(let reason) where !needsGPU {
            if report { RuneStandardIO.error("Rune CPU: offscreen GPU unavailable (\(reason))\n") }
            return nil
        }
    }

    /// Paint a runtime using this device's resident layers before drawing the frame.
    public func frame<State>(_ runtime: Runtime<State>, at time: Double) throws -> RenderFrame {
        let saved = runtime.offscreenExtentLimit
        defer { runtime.offscreenExtentLimit = saved }
        #if canImport(Metal)
        runtime.offscreenExtentLimit = Int(clamping: GpuDeviceLimits.metalTextureDimension(metal.device))
        return metal.frame(runtime, at: time)
        #elseif canImport(CRuneOffscreenGL)
        try context.makeCurrent()
        runtime.offscreenExtentLimit = Int(clamping: gl.gpuLimits.maxTextureDimension2D)
        return gl.frame(runtime, at: time)
        #else
        return runtime.renderFrame(at: time)
        #endif
    }

    /// A structural run may learn it needs a capture after poll has made
    /// progress. Preserve that exact frame, including the committed time.
    func repaint<State>(_ runtime: Runtime<State>) throws -> RenderFrame? {
        let saved = runtime.offscreenExtentLimit
        defer { runtime.offscreenExtentLimit = saved }
        #if canImport(Metal)
        runtime.offscreenExtentLimit = Int(clamping: GpuDeviceLimits.metalTextureDimension(metal.device))
        return metal.withFrameOutlines(runtime) { runtime.repaintWindowMaterials() }
        #elseif canImport(CRuneOffscreenGL)
        try context.makeCurrent()
        runtime.offscreenExtentLimit = Int(clamping: gl.gpuLimits.maxTextureDimension2D)
        return gl.repaintMaterials(runtime)
        #else
        return nil
        #endif
    }

    /// Rust's clamped_dims_px applies a saturating float conversion before
    /// bounding each dimension. Never cast a nonfinite input directly to Int.
    static func clampedDimsPx(_ size: Vec2, scale: Float, maxDimension: Int) -> (Int, Int) {
        let limit = max(1, maxDimension)
        func pixels(_ points: Float) -> Int {
            let value = (points * scale).rounded()
            guard value > 1 else { return 1 }
            return value >= Float(limit) ? limit : Int(value)
        }
        return (pixels(size.x), pixels(size.y))
    }

    /// Drop idle native import slots without invalidating active textures.
    public func trimUnusedSurfaces() {
        #if canImport(Metal)
        metal.trimUnusedSurfaces()
        #elseif canImport(CRuneOffscreenGL)
        guard (try? context.makeCurrent()) != nil else { return }
        gl.trimUnusedSurfaces()
        #endif
    }

    /// Return excess temporary storage between captures. A live glyph page
    /// keeps its coordinates and can still be used by the next draw.
    public func trimUnused() {
        #if canImport(Metal)
        metal.trimUnused()
        #elseif canImport(CRuneOffscreenGL)
        guard (try? context.makeCurrent()) != nil else { return }
        gl.trimUnused()
        #endif
    }

    /// Return idle scratch and transient layers, pruning a caller-owned
    /// image atlas when provided. Full rest keeps its live pages only while
    /// an image budget is active, and always releases the instance stream.
    public func giveBack(all: Bool = false, images: ImageAtlas? = nil) throws {
        #if canImport(Metal)
        guard !metal.renderEngine.uploader.directImages.binding else { throw ImageUploadError.activeDraw }
        let keep = all && metal.renderEngine.uploader.directImages.keepPagesForRest(images)
        if let images, !all || keep { _ = try metal.pruneImages(images) }
        metal.giveBack(all: all, residentCaches: false, keepingImages: keep)
        #elseif canImport(CRuneOffscreenGL)
        guard !gl.imageUploads.binding else { throw ImageUploadError.activeDraw }
        try context.makeCurrent()
        let keep = all && gl.imageUploads.keepPagesForRest(images)
        if let images, !all || keep { _ = try gl.pruneImages(images) }
        gl.giveBackForWindowRest(all: all, keepingImages: keep)
        #else
        throw OffscreenRenderError.unavailable("This platform has no offscreen GPU renderer")
        #endif
    }

    /// Release the retained root between captures. The next draw starts
    /// from a complete frame and can use incremental damage again.
    public func releaseDamageCopy() {
        #if canImport(Metal)
        metal.releaseDamageCopy()
        #elseif canImport(CRuneOffscreenGL)
        guard (try? context.makeCurrent()) != nil else { return }
        gl.releaseDamageCopy()
        #endif
    }

    public func layerStats() -> LayerStats {
        #if canImport(Metal)
        return metal.layerStats()
        #elseif canImport(CRuneOffscreenGL)
        return gl.layerStats()
        #else
        return LayerStats()
        #endif
    }

    /// The precision of this renderer's intermediate layers. Changing
    /// precision retires old-format caches before the next runtime paint.
    public var layerPrecision: LayerPrecision {
        #if canImport(Metal)
        metal.layerPrecision
        #elseif canImport(CRuneOffscreenGL)
        gl.layerPrecision
        #else
        .highPrecision
        #endif
    }

    public var layerFormat: GpuTextureFormat {
        #if canImport(Metal)
        metal.layerFormat
        #elseif canImport(CRuneOffscreenGL)
        gl.layerFormat
        #else
        .rgba16Float
        #endif
    }

    public var layerCacheBudget: UInt64 {
        #if canImport(Metal)
        metal.layerCacheBudget
        #elseif canImport(CRuneOffscreenGL)
        gl.layerCacheBudget
        #else
        0
        #endif
    }

    public func setLayerPrecision(_ precision: LayerPrecision) throws {
        #if canImport(Metal)
        metal.setLayerPrecision(precision)
        #elseif canImport(CRuneOffscreenGL)
        try context.makeCurrent()
        gl.setLayerPrecision(precision)
        #else
        throw OffscreenRenderError.unavailable("This platform has no offscreen GPU renderer")
        #endif
    }

    public func setLayerCacheBudget(_ bytes: Int) throws {
        #if canImport(Metal)
        metal.setLayerCacheBudget(bytes)
        #elseif canImport(CRuneOffscreenGL)
        try context.makeCurrent()
        gl.setLayerCacheBudget(bytes)
        #else
        throw OffscreenRenderError.unavailable("This platform has no offscreen GPU renderer")
        #endif
    }

    public func renderOffscreen(_ scene: RefScene, surfaces: [SurfaceDraw] = []) throws -> Frame {
        #if canImport(Metal)
        return try metal.renderOffscreen(scene, surfaces: surfaces)
        #elseif canImport(CRuneOffscreenGL)
        return try captureGL(width: scene.width, height: scene.height) {
            try gl.draw(scene, surfaces: surfaces)
        }
        #else
        throw OffscreenRenderError.unavailable("This platform has no offscreen GPU renderer")
        #endif
    }

    public func renderOffscreen(_ frame: RenderFrame) throws -> Frame {
        #if canImport(Metal)
        return try metal.renderOffscreen(frame)
        #elseif canImport(CRuneOffscreenGL)
        return try captureGL(width: frame.width, height: frame.height) {
            try gl.draw(frame)
        }
        #else
        throw OffscreenRenderError.unavailable("This platform has no offscreen GPU renderer")
        #endif
    }

    /// Evaluates `runtime` at `time`, uploads atlases/fade-stops/instances, and renders directly
    /// to an offscreen `Frame` (`Renderer::render_runtime_to_offscreen`, `#1910`).
    public func renderRuntimeToOffscreen<State>(_ runtime: Runtime<State>, at time: Double = 0.0) throws -> Frame {
        try withOffscreenRuntimeFrame(runtime, at: time) { built in
            let rendered = try renderOffscreen(built)
            runtime.answerRenderedCaptures(rendered)
            return rendered
        }
    }

    /// Draws into a reusable target and waits for completion without reading pixels.
    /// The returned instant marks command submission, before the completion wait.
    @discardableResult
    package func submitOffscreen(_ frame: RenderFrame) throws -> ContinuousClock.Instant {
        try submit(frame, using: nil as Submission<Void>?)
    }

    /// Measure the same compositor and damage path as a native window,
    /// without conflating it with a CPU readback of the entire target.
    @discardableResult
    package func submitOffscreen<State>(
        _ frame: RenderFrame, compositor: AnyCompositor<State>,
        runtime: Runtime<State>, at time: Double, dt: Float
    ) throws -> ContinuousClock.Instant {
        try submit(frame, using: Submission(compositor: compositor, runtime: runtime, time: time, dt: dt))
    }

    private struct Submission<State> {
        let compositor: AnyCompositor<State>
        let runtime: Runtime<State>
        let time: Double
        let dt: Float
    }

    private func submit<State>(_ frame: RenderFrame, using custom: Submission<State>?) throws -> ContinuousClock.Instant {
        #if canImport(Metal)
        guard frame.width > 0, frame.height > 0, frame.width <= 16_384, frame.height <= 16_384 else {
            throw RefSceneError.invalidDimensions(width: frame.width, height: frame.height)
        }
        let format: MTLPixelFormat = frame.srgbBlend ? .bgra8Unorm : .bgra8Unorm_srgb
        if submissionTarget?.width != frame.width || submissionTarget?.height != frame.height
            || submissionTarget?.pixelFormat != format {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: frame.width, height: frame.height, mipmapped: false
            )
            descriptor.usage = [.renderTarget, .shaderRead]
            descriptor.storageMode = .private
            submissionTarget = metal.device.makeTexture(descriptor: descriptor)
        }
        guard let target = submissionTarget, let commands = metal.commandQueue.makeCommandBuffer() else {
            throw OffscreenRenderError.capture("Cannot allocate the offscreen Metal target or command buffer")
        }
        try metal.withSyncElementShaders {
            if let custom {
                _ = try metal.encodeCompositor(custom.compositor, frame: frame, into: target, commandBuffer: commands,
                                               runtime: custom.runtime, dt: custom.dt, updateMilliseconds: 0)
            } else {
                try metal.drawRange(frame: frame, into: target, commandBuffer: commands).get()
            }
        }
        metal.resolveGpuTimer(commands)
        commands.commit()
        let submitted = ContinuousClock.now
        commands.waitUntilCompleted()
        if let error = commands.error { throw error }
        return submitted
        #elseif canImport(CRuneOffscreenGL)
        try context.bindFramebuffer(width: frame.width, height: frame.height)
        try gl.withSyncElementShaders {
            if let custom {
                _ = try gl.draw(frame, compositor: custom.compositor, runtime: custom.runtime,
                                at: custom.time, frameDelta: custom.dt)
            } else {
                try gl.draw(frame)
            }
        }
        gl.resolveGpuTimer()
        let submitted = try context.finishSubmission(gl.handle)
        #if os(Linux)
        if gl.needsSurfaceCompletionPoll { _ = gl.pollSurfaceCompletions() }
        #endif
        return submitted
        #else
        throw OffscreenRenderError.unavailable("This platform has no offscreen GPU renderer")
        #endif
    }

    package func renderOffscreen<State>(_ frame: RenderFrame, compositor: AnyCompositor<State>,
                                runtime: Runtime<State>, at time: Double, dt: Float) throws -> (Frame, Int) {
        #if canImport(Metal)
        var count = 0
        let pixels = try metal.renderEngine.renderOffscreen(frame, commandQueue: metal.commandQueue) { target, commands in
            count = try metal.encodeCompositor(compositor, frame: frame, into: target, commandBuffer: commands,
                                           runtime: runtime, dt: dt, updateMilliseconds: 0)
        }
        return (pixels, count)
        #elseif canImport(CRuneOffscreenGL)
        var count = 0
        let pixels = try captureGL(width: frame.width, height: frame.height) {
            count = try gl.draw(frame, compositor: compositor, runtime: runtime, at: time, frameDelta: dt)
        }
        return (pixels, count)
        #else
        throw OffscreenRenderError.unavailable("This platform has no offscreen GPU renderer")
        #endif
    }

    #if !canImport(Metal) && canImport(CRuneOffscreenGL)
    private func captureGL(width: Int, height: Int, draw: () throws -> Void) throws -> Frame {
        let frame = try gl.withSyncElementShaders {
            try context.withFramebuffer(width: width, height: height) {
                do {
                    try draw()
                    gl.resolveGpuTimer()
                } catch {
                    gl.abortGpuTimer()
                    throw error
                }
            }
        }
        #if os(Linux)
        if gl.needsSurfaceCompletionPoll { _ = gl.pollSurfaceCompletions() }
        #endif
        return frame
    }
    #endif

    deinit {
        #if !canImport(Metal) && canImport(CRuneOffscreenGL)
        do {
            try context.makeCurrent()
            gl.close()
        } catch {
            gl.abandon()
        }
        context.close()
        #endif
    }
}

public extension OffscreenGPURenderer {
    func shaderStatus(_ spec: ShaderSpec) -> ShaderStatus { shaderStatusByHash(spec.contentHash) }

    func shaderStatusByHash(_ hash: UInt64) -> ShaderStatus {
        #if canImport(Metal)
        metal.shaderStatusByHash(hash)
        #elseif canImport(CRuneOffscreenGL)
        gl.shaderStatusByHash(hash)
        #else
        .pending
        #endif
    }

    func syncElementShaderStatuses(watched: [UInt64], report: (UInt64, ShaderStatus) -> Void) {
        #if canImport(Metal)
        metal.syncElementShaderStatuses(watched: watched, report: report)
        #elseif canImport(CRuneOffscreenGL)
        guard (try? context.makeCurrent()) != nil else { return }
        gl.syncElementShaderStatuses(watched: watched, report: report)
        #endif
    }

    func watchElementShaders(_ watched: [UInt64], report: (UInt64, ShaderStatus) -> Void) {
        syncElementShaderStatuses(watched: watched) { hash, status in
            if watched.contains(hash) { report(hash, status) }
        }
    }

    /// Queue a set of element shaders for background prewarming.
    func setPrewarmShaders(_ specs: some Sequence<ShaderSpec>) {
        #if canImport(Metal)
        metal.setPrewarmShaders(specs)
        #elseif canImport(CRuneOffscreenGL)
        gl.setPrewarmShaders(specs)
        #endif
    }

    var prewarmShaders: [ShaderSpec] {
        #if canImport(Metal)
        metal.prewarmShaders
        #elseif canImport(CRuneOffscreenGL)
        gl.prewarmShaders
        #else
        []
        #endif
    }

    /// Offscreen renderers have no first window presentation. Call this
    /// method to start the registered batch before the next capture.
    func warmElementShaders() {
        #if canImport(Metal)
        metal.warmElementShaders()
        #elseif canImport(CRuneOffscreenGL)
        gl.warmElementShaders()
        #endif
    }

    func prewarmShader(_ spec: ShaderSpec) {
        #if canImport(Metal)
        metal.prewarmShader(spec)
        #elseif canImport(CRuneOffscreenGL)
        gl.prewarmShader(spec)
        #endif
    }

    func waitCompactGlyphs() throws {
        #if canImport(Metal)
        metal.waitCompactGlyphs()
        #elseif canImport(CRuneOffscreenGL)
        try context.makeCurrent()
        gl.waitCompactGlyphs()
        #endif
    }

    func waitElementShaders() throws {
        #if canImport(Metal)
        metal.waitElementShaders()
        #elseif canImport(CRuneOffscreenGL)
        try context.makeCurrent()
        gl.waitElementShaders()
        #endif
    }
}

extension OffscreenGPURenderer {
    /// Uploads the changed slots of a manually placed atlas. By default a GPU
    /// frame releases the CPU shadows. Retain them during CPU/GPU handover.
    @discardableResult
    public func uploadImages(_ images: inout ImageAtlas, retainingCPU: Bool = false) throws -> UploadedImages {
        #if canImport(Metal)
        return try metal.uploadImages(&images, retainingCPU: retainingCPU)
        #elseif canImport(CRuneOffscreenGL)
        try context.makeCurrent()
        return try gl.uploadImages(&images, retainingCPU: retainingCPU)
        #else
        throw OffscreenRenderError.unavailable("This platform has no offscreen GPU renderer")
        #endif
    }

    @discardableResult
    public func uploadImagesRetainingCPU(_ images: inout ImageAtlas) throws -> UploadedImages {
        try uploadImages(&images, retainingCPU: true)
    }

    /// Image instances in this frame address pages from the supplied
    /// publication. Other frame resources and layer semantics are unchanged.
    public func renderOffscreen(_ frame: RenderFrame, images: UploadedImages) throws -> Frame {
        #if canImport(Metal)
        return try metal.renderOffscreen(frame, images: images)
        #elseif canImport(CRuneOffscreenGL)
        return try gl.imageUploads.withBinding(images) {
            try renderOffscreen(gl.imageUploads.bindingFrame(frame))
        }
        #else
        throw OffscreenRenderError.unavailable("This platform has no offscreen GPU renderer")
        #endif
    }

    public func renderOffscreen(_ frame: RenderFrame, images: inout ImageAtlas, retainingCPU: Bool = false) throws -> Frame {
        try renderOffscreen(frame, images: uploadImages(&images, retainingCPU: retainingCPU))
    }

    /// Releases GPU pages whose corresponding shelf was removed, emptied
    /// or resized by ImageAtlas.rest() or trimUnused().
    @discardableResult
    public func pruneImages(_ images: ImageAtlas) throws -> Bool {
        #if canImport(Metal)
        return try metal.pruneImages(images)
        #elseif canImport(CRuneOffscreenGL)
        try context.makeCurrent()
        return try gl.pruneImages(images)
        #else
        throw OffscreenRenderError.unavailable("This platform has no offscreen GPU renderer")
        #endif
    }

    @discardableResult
    public func clearImages() throws -> Bool {
        #if canImport(Metal)
        return try metal.clearImages()
        #elseif canImport(CRuneOffscreenGL)
        try context.makeCurrent()
        return try gl.clearImages()
        #else
        throw OffscreenRenderError.unavailable("This platform has no offscreen GPU renderer")
        #endif
    }

    /// Excludes transparent stand-ins and ordinary RenderFrame images.
    public var imageTextureCount: Int {
        #if canImport(Metal)
        return metal.imageTextureCount
        #elseif canImport(CRuneOffscreenGL)
        return gl.imageUploads.textureCount
        #else
        return 0
        #endif
    }

    public var imageTextureBytes: UInt64 {
        #if canImport(Metal)
        return metal.imageTextureBytes
        #elseif canImport(CRuneOffscreenGL)
        return gl.imageUploads.textureBytes
        #else
        return 0
        #endif
    }

    public var hasImages: Bool { imageTextureCount > 0 }
}

extension OffscreenGPURenderer {
    /// Native formats supported by this renderer before applying a caller's
    /// optional compression mask.
    public var compressionFeatures: GpuRequiredFeatures {
        #if canImport(Metal)
        return MetalCapabilities(device: metal.device, includeCounters: false).features
            .intersection([.textureCompressionASTC, .textureCompressionBC])
        #elseif canImport(CRuneOffscreenGL)
        return gl.imageWriter?.features ?? []
        #else
        return []
        #endif
    }

    /// Force a bounded RGBA fallback for selected native block formats.
    public func setDisabledCompressionFeatures(_ disabled: GpuRequiredFeatures) {
        #if canImport(Metal)
        metal.setDisabledCompressionFeatures(disabled)
        #elseif canImport(CRuneOffscreenGL)
        gl.setDisabledCompressionFeatures(disabled)
        #endif
    }
}
