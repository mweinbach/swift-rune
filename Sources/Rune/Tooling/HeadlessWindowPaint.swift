// crates/rune/src/window/host/shared.rs and tooling/virtual_desktop
import RuneRef

/// One paint per hosted window per step. A frame observer, compositor and
/// screenshot can all want the same result without stepping the runtime twice.
final class HeadlessWindowPaint<State> {
    let reports: FrameReports<State>?
    private(set) var compositor: AnyCompositor<State>?
    private(set) var pixels: Result<Frame, any Error>?
    private var lastCompositedTime: Double?
    private var drawCount = 1
    private lazy var referenceKey = DeviceKey.next()

    init(spec: AppWindowSpec<State>, key: String) {
        var resolved = spec
        resolved.key = key
        reports = FrameReports.forSpec(resolved, drawnInterval: 0)
        compositor = spec.compositor
    }

    var animating: Bool { compositor?.isAnimating == true }

    func invalidate() {
        pixels = nil
        drawCount = 1
    }

    func begin(_ runtime: Runtime<State>, presenting: Bool = true) -> FrameRedraw<State>? {
        invalidate()
        guard presenting else { return nil }
        let attempt = FrameRedraw(reports, runtime: runtime)
        attempt?.latchInput()
        return attempt
    }

    /// The compositor itself survives a temporary device release.
    func releaseHidden() {
        invalidate()
        if lastCompositedTime != nil { compositor?.releaseGpu() }
        lastCompositedTime = nil
    }

    func close() {
        releaseHidden()
        compositor = nil
    }

    private func step(at time: Double) -> Float {
        defer { lastCompositedTime = time }
        return Float(max(0, time - (lastCompositedTime ?? time)))
    }

    func render(_ frame: RenderFrame, using gpu: OffscreenGPURenderer, runtime: Runtime<State>) throws -> Frame {
        guard let compositor else { return try gpu.renderOffscreen(frame) }
        let now = runtime.currentTime
        let (result, draws) = try gpu.renderOffscreen(frame, compositor: compositor,
                                                     runtime: runtime, at: now, dt: step(at: now))
        drawCount = draws
        return result
    }

    func render(_ scene: RefScene, surfaces: [RefSurfaceDraw], runtime: Runtime<State>) throws -> Frame {
        if let compositor {
            let frame = CompositorFrame(deviceKey: referenceKey, pixelSize: (scene.width, scene.height),
                                        dt: step(at: runtime.currentTime), updateMilliseconds: 0,
                                        srgbBlend: runtime.srgbBlend, runtime: runtime)
            compositor.render(frame: frame)
            if !compositor.drawsOwnContent && frame.uiDrawCount == 0 { frame.drawUI() }
            drawCount = frame.uiDrawCount
            frame.endFrame()
        }
        return try RuneRef.render(scene, surfaces: surfaces)
    }

    func finish(
        _ attempt: FrameRedraw<State>?, runtime: Runtime<State>, key: String, at now: Double,
        renderer: OffscreenGPURenderer?, rendered: RenderFrame?, scene: RefScene?, skipsRender: Bool = false,
        capture: () throws -> Frame
    ) {
        guard compositor != nil || reports?.needsRecord == true || reports?.onInspectDrawn != nil
                || runtime.hasPendingAfterPresented || runtime.hasPendingFrameCaptures else { return }
        let updated = RuneExecutionContext.hostUptime
        if skipsRender && !runtime.hasPendingFrameCaptures {
            finishEncoded(attempt, runtime: runtime, key: key, at: now, updated: updated,
                          renderer: nil, rendered: nil, scene: scene)
            return
        }
        let result = Result { try FrameStageEmitter.withStage(.encode, capture) }
        pixels = result
        guard case .success(let frame) = result else {
            if case .failure(let error) = result { runtime.cancelFrameCaptures(.failed(String(describing: error))) }
            attempt?.skipped(.surface)
            runtime.cancelAfterPresented()
            return
        }
        runtime.answerRenderedCaptures(frame)
        finishEncoded(attempt, runtime: runtime, key: key, at: now, updated: updated,
                      renderer: renderer, rendered: rendered, scene: scene)
    }

    /// The same presentation and observer path also applies when a consumer
    /// lends us its own texture. Only the final exposure sample is presented.
    func drawGPU(
        _ frame: RenderFrame, capture: HeadlessGpuCapture, runtime: Runtime<State>, key: String,
        attempt: FrameRedraw<State>?, shutter: Bool, last: Bool, exposure: inout ShutterAccumulator
    ) throws -> GpuFrameOutput {
        let now = runtime.currentTime
        let updated = RuneExecutionContext.hostUptime
        let updateMs = max(0, updated - (attempt?.start ?? updated)) * 1000
        let output: GpuFrameOutput
        do {
            output = try FrameStageEmitter.withStage(.encode) {
                try capture.draw(frame: frame, runtime: runtime, compositor: compositor, at: now,
                                 dt: step(at: now), updateMs: updateMs, transparent: runtime.windowEffects.transparent,
                                 shutter: shutter, last: last, exposure: &exposure)
            }
        } catch {
            attempt?.skipped(.surface)
            runtime.cancelAfterPresented()
            throw error
        }
        if last {
            pixels = output.frame.map(Result.success)
            drawCount = output.draws
            finishEncoded(attempt, runtime: runtime, key: key, at: now, updated: updated,
                          renderer: capture.renderer, rendered: frame, scene: nil)
        }
        return output
    }

    /// Inspector sessions already have a submitted frame, with or without
    /// a readback. Record that submission without running the compositor again.
    func finishEncoded(
        _ attempt: FrameRedraw<State>?, runtime: Runtime<State>, key: String, at now: Double, updated: Double,
        renderer: OffscreenGPURenderer?, rendered: RenderFrame?, scene: RefScene?, draws: Int? = nil
    ) {
        runtime.submittedWithoutClock(frameSeq: reports?.nextSeq)
        let stamp = RuneExecutionContext.hostUptime
        attempt?.finish(runtime, renderer: renderer)
        if let reports, let attempt, reports.needsRecord {
            let glyphs = rendered?.instances.count(where: { $0.params.y == KIND_GLYPH })
                ?? scene?.primitives.count(where: { $0.kind == .glyph }) ?? 0
            reports.record(FrameEncoded(
                frameMs: (stamp - attempt.start) * 1000, updateMs: (updated - attempt.start) * 1000,
                encodeMs: (stamp - updated) * 1000, committed: runtime.viewCommitCount != attempt.commitsBefore,
                primitives: rendered?.instances.count ?? scene?.primitives.count ?? 0, glyphs: glyphs,
                animating: runtime.isAnimating || animating, drawCount: draws ?? drawCount, at: stamp,
                window: key, started: attempt.start
            ))
            if reports.hasPendingDrawn(at: now) {
                _ = runtime.updateIf(at: now) { state, tx in
                    reports.flush(state: &state, tx: &tx, at: now, force: true)
                }
            }
        }
        reports?.inspect(runtime)
    }
}
