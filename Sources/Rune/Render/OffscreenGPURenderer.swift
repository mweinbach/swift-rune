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
    let deviceKey: DeviceKey
    #if canImport(Metal)
    let metal: MetalRenderer
    private var submissionTarget: MTLTexture?
    #elseif canImport(CRuneOffscreenGL)
    private let context: OffscreenGLContext
    let gl: PortableGLRenderer
    #endif

    public init(reportAdapter: Bool = false) throws {
        #if canImport(Metal)
        do {
            metal = try MetalRenderer()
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
        } catch {
            context.close()
            throw error
        }
        self.context = context
        deviceKey = DeviceKey.next()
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
        #if canImport(Metal)
        return metal.frame(runtime, at: time)
        #elseif canImport(CRuneOffscreenGL)
        try context.makeCurrent()
        return gl.frame(runtime, at: time)
        #else
        return runtime.renderFrame(at: time)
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
        let built = try frame(runtime, at: time)
        return try renderOffscreen(built)
    }

    /// Draws into a reusable target and waits for completion without reading pixels.
    /// The returned instant marks command submission, before the completion wait.
    @discardableResult
    package func submitOffscreen(_ frame: RenderFrame) throws -> ContinuousClock.Instant {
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
        try metal.drawRange(frame: frame, into: target, commandBuffer: commands).get()
        commands.commit()
        let submitted = ContinuousClock.now
        commands.waitUntilCompleted()
        if let error = commands.error { throw error }
        return submitted
        #elseif canImport(CRuneOffscreenGL)
        try context.bindFramebuffer(width: frame.width, height: frame.height)
        try gl.draw(frame)
        let submitted = try context.finishSubmission(gl.handle)
        #if os(Linux)
        if gl.needsSurfaceCompletionPoll { _ = gl.pollSurfaceCompletions() }
        #endif
        return submitted
        #else
        throw OffscreenRenderError.unavailable("This platform has no offscreen GPU renderer")
        #endif
    }

    func renderOffscreen<State>(_ frame: RenderFrame, compositor: AnyCompositor<State>,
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
        let frame = try context.withFramebuffer(width: width, height: height, draw)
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
