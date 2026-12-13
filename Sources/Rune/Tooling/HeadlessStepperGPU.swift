// crates/rune/src/tooling/headless/stepper/frame.rs
import RuneRef

/// Reuses the ordinary headless capture machinery, but synchronizes each
/// submission before returning to a caller who may immediately step again.
final class HeadlessStepperGPU {
    let driver: GpuSinkDriver?
    private let device: GpuFrameDevice
    private let timer: HeadlessGpuTimer?
    private var target: GpuFrameTexture?
    private var staging: GpuReadbackSlot?

    init(_ renderer: OffscreenGPURenderer, destination: GpuSinkDriver.Destination?,
         config: HeadlessStepperConfig) throws {
        let driver = try destination.map {
            try GpuSinkDriver($0, renderer: renderer, srgbBlend: config.pixelFormat.srgbBlend, depth: 1)
        }
        self.driver = driver
        self.device = try driver?.device ?? GpuFrameDevice(renderer)
        self.timer = config.gpuTimestamps ? HeadlessGpuTimer(renderer) : nil
    }

    private func workingTarget(width: Int, height: Int, format: GpuTextureFormat) throws -> GpuFrameTexture {
        if let target, target.width == width, target.height == height, target.format == format { return target }
        let texture = try device.makeTexture(width: width, height: height, format: format,
                                             usage: [.renderAttachment, .copySrc, .textureBinding])
        target = texture
        return texture
    }

    private func copy(_ source: GpuFrameTexture, commands: GpuFrameCommands) throws -> GpuReadbackSlot {
        let slot: GpuReadbackSlot
        if let staging, staging.width == source.width, staging.height == source.height, staging.format == source.format {
            slot = staging
        } else {
            slot = try GpuReadbackSlot(source)
        }
        // Only return a successfully read allocation to the cache. No failed
        // submission, map, or sink hook can leave stale bytes for another step.
        staging = nil
        try slot.copy(commands, source: source)
        return slot
    }

    func render<State>(
        _ frame: RenderFrame, runtime: Runtime<State>, compositor: AnyCompositor<State>?,
        format: GpuTextureFormat, transparent: Bool, at time: Double, dt: Float,
        sinkIndex: Int?, companion: Bool, timing: inout PassTimings
    ) throws -> (Frame?, LinearRGBAFrame?, Int) {
        let width = frame.width, height = frame.height
        let sink = sinkIndex == nil ? nil : driver
        let needPixels = sink == nil || companion || sink?.plan.needsHDRPass == true
        let needCopy = needPixels || runtime.hasPendingFrameCaptures
        let acquired: CapturedGpuFrame?
        let source: GpuFrameTexture
        if let sink, let index = sinkIndex {
            (acquired, source) = try sink.renderTarget(
                width: width, height: height, scale: runtime.pixelScale, index: index, time: time,
                readback: needCopy, separate: transparent
            )
        } else {
            acquired = nil
            source = try workingTarget(width: width, height: height, format: format)
        }
        let commands = try GpuFrameCommands(acquired?.texture ?? source)
        func draw() throws -> Int {
            try commands.render(frame, into: source, compositor: compositor, runtime: runtime,
                                at: time, dt: dt, updateMs: timing.updateMs)
        }
        let draws = try timer?.measure(on: commands, draw) ?? draw()
        try sink?.resolveTarget(commands, source: source, transparent: transparent)
        let read = needCopy ? try copy(source, commands: commands) : nil
        let submit = RuneExecutionContext.hostUptime
        if let sink, let acquired {
            try sink.submit(commands, frame: acquired)
        } else {
            try commands.commit()
        }
        let submitted = RuneExecutionContext.hostUptime
        timing.passes.append(RenderPassTiming(name: "submit", cpuMs: (submitted - submit) * 1_000, passCount: 0))
        try commands.complete(wait: true)
        timing.gpuMs = timer?.read(commands)
        let raw = try read?.take()
        staging = read
        if let raw, let captureFormat = CaptureFormat(textureFormat: source.format) {
            runtime.answerFrameReadback(raw, width: width, height: height, format: captureFormat, srgbBlend: frame.srgbBlend)
        }
        // Captures reflect the successful draw even if the client rejects
        // the completed texture. Before submission there is no such image.
        do {
            try sink?.drain()
        } catch {
            runtime.submittedWithoutClock()
            throw error
        }
        guard needPixels, let raw else { return (nil, nil, draws) }
        let format = source.format
        var rgba = CapturePixels.decodeRGBA8(raw, format: format, premultiplied: true)
        let linear: LinearRGBAFrame?
        if GpuCapturePlan.isHighDepth(format) {
            linear = .highDepth(width: width, height: height, raw: raw, format: format)
        } else {
            DragImage.toStraightRGBA(&rgba, bgra: false, srgbTarget: !frame.srgbBlend)
            linear = nil
        }
        let readMs = (RuneExecutionContext.hostUptime - submitted) * 1_000
        timing.passes.append(RenderPassTiming(name: "readback", cpuMs: readMs, passCount: 0))
        return (Frame(width: width, height: height, rgba: rgba), linear, draws)
    }
}
