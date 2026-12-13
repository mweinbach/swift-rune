#if !os(WASI)
import Foundation
import RuneRef
#if os(Windows) || os(Linux)
import CRuneGL
#if os(Windows)
import CRuneWin32
#else
import CRuneLinux
#endif
#endif

/// One reusable renderer per inspected window. Reusing the device keeps
/// compositor resources, layer caches and the offscreen target alive while
/// a hidden window cannot use its swapchain.
final class InspectionSurface<State> {
    private let runtime: Runtime<State>
    private let compositor: AnyCompositor<State>?
    private let referenceKey = DeviceKey.next()
    private var gpu: OffscreenGPURenderer?
    private var acquire: (() throws -> OffscreenGPURenderer?)?

    init(_ runtime: Runtime<State>, compositor: AnyCompositor<State>? = nil, gpu: OffscreenGPURenderer? = nil,
         acquire: (() throws -> OffscreenGPURenderer?)? = nil) {
        self.runtime = runtime
        self.compositor = compositor
        self.gpu = gpu
        self.acquire = acquire
    }

    var animating: Bool { compositor?.isAnimating == true }

    /// Steps layout and the compositor exactly once, irrespective of how
    /// many snapshots or application requests need the presented pixels.
    func draw(at now: Double, dt: Float, readback: Bool) throws -> Frame? {
        try draw(at: now, dt: dt, readback: readback, reportingTo: nil, key: "")
    }

    /// A headless inspector is the window's presenter. A native window's
    /// offscreen fallback must leave reporting to its real presentation loop.
    func draw(at now: Double, dt: Float, readback: Bool,
              reportingTo paint: HeadlessWindowPaint<State>?, key: String) throws -> Frame? {
        let wasHosted = CaptureRegistry.withHost(runtime.runtimeId, create: false) { $0.hosted } ?? false
        if !wasHosted { runtime.setCaptureHosted(true) }
        defer { if !wasHosted { runtime.setCaptureHosted(false) } }
        let attempt = paint?.begin(runtime)
        defer { attempt?.end() }
        func update<T>(_ body: () throws -> T) rethrows -> T {
            guard attempt != nil else { return try body() }
            return try FrameStageEmitter.withStage(.runtime, body)
        }
        do {
            if let acquire {
                gpu = try acquire()
                self.acquire = nil
            }
            let pixels: Frame?
            let updated: Double
            var draws = 1
            var rendered: RenderFrame?
            var reference: RefScene?
            if let gpu {
                let frame = try update { try gpu.frame(runtime, at: now) }
                if attempt != nil { rendered = frame }
                updated = attempt == nil ? 0 : RuneExecutionContext.hostUptime
                let encode = attempt.map { _ in FrameStageEmitter.enter(.encode) }
                defer { encode?.end() }
                if let compositor {
                    (pixels, draws) = try gpu.renderOffscreen(frame, compositor: compositor, runtime: runtime,
                                                              at: now, dt: dt)
                } else if readback || runtime.hasPendingFrameCaptures {
                    pixels = try gpu.renderOffscreen(frame)
                } else {
                    try gpu.submitOffscreen(frame)
                    pixels = nil
                }
            } else {
                let scene = update { runtime.referenceCaptureFrame(at: now) }
                if attempt != nil { reference = scene }
                updated = attempt == nil ? 0 : RuneExecutionContext.hostUptime
                let encode = attempt.map { _ in FrameStageEmitter.enter(.encode) }
                defer { encode?.end() }
                if let compositor {
                    let frame = CompositorFrame<State>(
                        deviceKey: referenceKey, pixelSize: (scene.width, scene.height),
                        dt: dt, updateMilliseconds: 0, srgbBlend: runtime.srgbBlend, runtime: runtime)
                    compositor.render(frame: frame)
                    if !compositor.drawsOwnContent && frame.uiDrawCount == 0 { frame.drawUI() }
                    draws = frame.uiDrawCount
                    frame.endFrame()
                }
                if readback || runtime.hasPendingFrameCaptures {
                    let surfaces = try NativeSurfaceReference.capture(runtime.surfaces, srgbBlend: scene.srgbBlend)
                    pixels = try RuneRef.render(scene, surfaces: surfaces)
                } else {
                    pixels = nil
                }
            }
            if let pixels { runtime.answerRenderedCaptures(pixels) }
            runtime.serviceGpuResources(gpu, at: now)
            paint?.finishEncoded(attempt, runtime: runtime, key: key, at: now, updated: updated,
                                 renderer: gpu, rendered: rendered, scene: reference, draws: draws)
            return pixels
        } catch {
            for request in runtime.takeFrameCaptures() {
                runtime.answerFrameCapture(id: request.id, result: .failure(.failed(error.localizedDescription)))
            }
            attempt?.skipped(.surface)
            if paint != nil { runtime.cancelAfterPresented() }
            throw error
        }
    }
}

#if os(Linux) || os(Windows)
extension Runtime {
    /// Read the actual back buffer after the compositor and before swap.
    /// Rune's GL presentation shader has already produced straight sRGB.
    func inspectPresentedGL(_ frame: RenderFrame) {
        guard hasPendingFrameCaptures else { return }
        #if os(Windows)
        let resolve: RuneGLResolve = rune_win_gl_proc
        #else
        let resolve: RuneGLResolve = rune_linux_gl_proc
        #endif
        capturePresentedGL(frame, resolve: resolve)
    }
}
#endif
#endif
