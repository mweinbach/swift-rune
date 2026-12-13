import Foundation
import RuneRef

/// Select CPU companion outputs independently of GPU residency. The in-process
/// Swift runner also returns a final image when no file output is configured.
struct HeadlessGpuCapture {
    private enum Destination {
        case sink(GpuSinkDriver)
        case recording(HeadlessRecording)
    }
    private let destination: Destination
    var companion: HeadlessRecording?
    var deferred: Bool {
        if case .recording = destination { return true }
        return companion != nil
    }
    var renderer: OffscreenGPURenderer {
        switch destination {
        case .sink(let driver): driver.device.renderer
        case .recording(let stream): stream.device.renderer
        }
    }
    let sample: Bool
    var lights: [[Float]]?
    let scale: Float
    let index: Int
    let time: Double
    let readback: Bool
    let wide: Bool
    let preview: Bool
    let overlay: HeadlessInputOverlay

    init(driver: GpuSinkDriver, args: ToolingArgs, scale: Float, index: Int, time: Double,
         sample: Bool, cpuSink: Bool, snapshot: Bool, first: Bool, preview: Bool, overlay: HeadlessInputOverlay) {
        self.destination = .sink(driver)
        self.sample = sample
        self.scale = scale
        self.index = index
        self.time = time
        let dump = sample && (args.outDir != nil || args.framesDir != nil)
        let implicitSnap = args.snapPath != nil && args.untilIdle != nil && args.atTime == nil
            && args.atMarkExpr == nil && args.atMark == nil
        self.readback = cpuSink || dump || snapshot || implicitSnap || (first && args.firstPixels)
            || args.videoPath != nil || (sample && args.stripPath != nil)
        self.wide = dump || args.videoPath != nil
        self.preview = preview
        self.overlay = overlay
    }

    init(recording: HeadlessRecording, scale: Float, index: Int, time: Double, sample: Bool,
         overlay: HeadlessInputOverlay) {
        self.destination = .recording(recording)
        self.scale = scale
        self.index = index
        self.time = time
        self.sample = sample
        self.overlay = overlay
        readback = true
        wide = false
        preview = false
    }

    func reblend<State>(_ runtime: Runtime<State>) throws {
        if case .sink(let driver) = destination { try driver.reblend(runtime) }
    }

    func draw<State>(
        frame: RenderFrame, runtime: Runtime<State>, compositor: AnyCompositor<State>?,
        at now: Double, dt: Float, updateMs: Double, transparent: Bool,
        shutter: Bool, last: Bool, exposure: inout ShutterAccumulator
    ) throws -> GpuFrameOutput {
        func encode(_ commands: GpuFrameCommands, _ target: GpuFrameTexture) throws -> Int {
            let count = try commands.render(frame, into: target, compositor: compositor, runtime: runtime,
                                            at: now, dt: dt, updateMs: updateMs)
            commands.captureFrame(runtime, from: target, srgbBlend: frame.srgbBlend)
            if case .sink(let driver) = destination { try driver.paint(overlay, using: commands, into: target) }
            return count
        }
        let driver: GpuSinkDriver
        switch destination {
        case .recording(let stream):
            return try stream.submit(frame: frame, capture: self, transparent: transparent, draw: encode)
        case .sink(let active): driver = active
        }
        if shutter {
            let draws = try driver.sample(width: frame.width, height: frame.height, exposure: &exposure, draw: encode)
            if last {
                let resolved = try driver.submitExposure(exposure, scale: scale, index: index, time: time,
                                                         transparent: transparent, wide: wide)
                return GpuFrameOutput(draws: draws, frame: resolved.frame, wide: resolved.wide, color: resolved.color)
            }
            return GpuFrameOutput(draws: draws, frame: nil, wide: nil, color: .srgb)
        }
        return try driver.render(width: frame.width, height: frame.height, scale: scale, index: index, time: time,
                                 transparent: transparent, readback: readback, wide: wide, preview: preview,
                                 captureRequested: runtime.hasPendingFrameCaptures,
                                 recording: companion.map { ($0, self) }, draw: encode)
    }
}

extension HeadlessRunner.HeadlessRunPrepared {
    @inline(never)
    func draw(
        _ cap: HeadlessRunner.CapturedHeadlessFrame, capture: HeadlessGpuCapture,
        at now: Double, attempt: FrameRedraw<State>?, shutter: Bool, last: Bool,
        exposure: inout ShutterAccumulator
    ) throws -> GpuFrameOutput {
        guard let frame = cap.renderFrame else {
            throw OffscreenRenderError.unavailable("GpuFrameSink needs an offscreen GPU renderer")
        }
        let dt = Float(max(0, now - (lastCompositedTime ?? now)))
        lastCompositedTime = now
        let encodeStart = RuneExecutionContext.hostUptime
        let updateMs = max(0, encodeStart - (attempt?.start ?? encodeStart)) * 1000
        let output = try FrameStageEmitter.withStage(.encode) {
            try capture.draw(frame: frame, runtime: runtime, compositor: compositor, at: now, dt: dt,
                             updateMs: updateMs, transparent: transparent || windowOptions?.transparent == true,
                             shutter: shutter, last: last, exposure: &exposure)
        }
        if last {
            let stamp = RuneExecutionContext.hostUptime
            attempt?.finish(runtime, renderer: gpu)
            report(cap, at: now, drawCount: output.draws,
                   commitsBefore: attempt?.commitsBefore ?? runtime.viewCommitCount,
                   updateMs: updateMs, encodeMs: max(0, stamp - encodeStart) * 1000, stamp: stamp)
        }
        return output
    }
}
