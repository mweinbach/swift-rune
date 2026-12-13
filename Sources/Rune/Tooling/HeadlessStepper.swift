import Foundation
import RuneMotion
import RuneRef
#if canImport(Metal)
import Metal
#endif

extension App {
    /// Creates a single-window session driven exclusively by its virtual clock.
    public func headlessStepper(_ config: HeadlessStepperConfig = .init()) throws -> HeadlessStepper<State> {
        try HeadlessStepper(self, config: config)
    }

    /// Reuse a caller-owned renderer on its owning thread.
    public func headlessStepperWithGPU(
        _ renderer: OffscreenGPURenderer, config: HeadlessStepperConfig = .init()
    ) throws -> HeadlessStepper<State> {
        try HeadlessStepper(self, config: config, renderer: renderer)
    }

    #if canImport(Metal)
    public func headlessStepperWithGPU(
        _ gpu: ExternalGpu, config: HeadlessStepperConfig = .init()
    ) throws -> HeadlessStepper<State> {
        try withGpu(gpu).headlessStepper(config)
    }
    #endif
}

/// Pull-based frame production for offline export and tests. Create, step and release
/// the session on one thread, as required by the offscreen GPU renderer.
public final class HeadlessStepper<State> {
    private let host: HeadlessRunner.HeadlessRunPrepared<State>
    private let config: HeadlessStepperConfig
    private let stages: HostObservability
    private let spans: StageTimings
    private let gpu: HeadlessStepperGPU?
    private var sinkIndex = 0
    private var failed = false
    private var finished = false
    private var stepping = false
    private var hasSinks: Bool { gpu?.driver != nil || host.spec.frameSink != nil }
    private var pixels: RGBAFrame?
    private var linear: LinearRGBAFrame?
    private var renderedFormat: GpuTextureFormat = OFFSCREEN_FORMAT
    private var started = false
    private var recordHistory = false
    private var fixedOriginFrame: UInt64 = 0
    private var fixedOriginTime: Double = 0
    private var virtualClock: Double = 0
    private var exposure = ShutterAccumulator()

    public private(set) var frameIndex: UInt64 = 0
    public private(set) var timeS: Double = 0
    public private(set) var lastTimings: PassTimings?
    public private(set) var timingsHistory: [PassTimings] = []
    public var runtime: Runtime<State> { host.runtime }
    public var renderer: OffscreenGPURenderer? { host.gpu }
    public var fps: Double { config.fps }
    public var scale: Float { runtime.pixelScale }
    public var logicalSize: Vec2 { runtime.viewport }
    public var pixelSize: (Int, Int) { (host.surfaceW, host.surfaceH) }
    public var state: State {
        get { runtime.state }
        set { update { state, _ in state = newValue } }
    }

    public init(
        _ app: App<State>, config: HeadlessStepperConfig = .init(), renderer: OffscreenGPURenderer? = nil
    ) throws {
        try config.validate()
        try HeadlessStepperConfig.checkSize(config.size ?? app.size, scale: config.scale)
        if let scene = config.scene, app.sceneRegistry[scene] == nil {
            throw ToolingError.invalidArgument("Unknown headless scene \"\(scene)\"")
        }
        var args = ToolingArgs()
        args.fps = config.fps
        args.pixelScale = max(0.5, config.scale)
        args.viewportOverride = config.size
        args.darkOverride = config.dark
        args.sceneName = config.scene
        args.forceCPU = app.gpuBackendPreference == .software
        var selected = renderer
        #if canImport(Metal)
        if selected == nil, let gpu = app.externalGpuValue {
            selected = try OffscreenGPURenderer(gpu: gpu)
        }
        #endif
        let destination = app.gpuFrameSinkHook.map { GpuSinkDriver.Destination($0, pixelFormat: config.pixelFormat) }
        let blend = config.pixelFormat.srgbBlend
        let plan = try destination?.plan(srgbBlend: blend)
        Credentials.noteHeadlessRuntime()
        let prepared = try RuneMultiWindow.withOpenedScope {
            try HeadlessRunner.prepareApp(
                app.srgbBlend(plan?.srgbBlend ?? blend), args: args,
                publishRun: false, renderer: selected, settleTimeoutSeconds: config.settleTimeoutSeconds
            )
        }
        guard case let .prepared(host) = prepared else {
            throw ToolingError.invalidArgument("Headless session did not start")
        }
        do {
            if let renderer = host.gpu {
                self.gpu = try HeadlessStepperGPU(renderer, destination: destination, config: config)
            } else {
                guard destination == nil else {
                    throw OffscreenRenderError.unavailable("A headless GpuFrameSink requires a GPU renderer")
                }
                self.gpu = nil
            }
        } catch {
            host.compositor?.releaseGpu()
            host.close()
            throw error
        }
        self.host = host
        self.config = config
        let spans = StageTimings()
        self.spans = spans
        self.stages = host.reports?.host ?? HostObservability(windowKey: host.windowKey)
        self.stages.timer = { event in spans.observe(event) }
        host.transparent = config.transparent || host.windowOptions?.transparent == true
    }

    deinit { try? close(dropping: true) }

    /// Finish both sinks synchronously, propagating finalization errors.
    /// Releasing a stepper also closes it, but cannot report those errors.
    public func finish() throws { try close(dropping: false) }

    private func close(dropping: Bool) throws {
        guard !finished else { return }
        guard !stepping else { throw ToolingError.invalidArgument("Cannot finish during a headless step") }
        finished = true
        defer {
            host.compositor?.releaseGpu()
            host.close()
        }
        guard !failed else { return }
        do { try gpu?.driver?.finish() }
        catch where dropping {
            // Drop is best-effort for each sink independently. An explicit
            // finish propagates the first error and stops immediately.
        }
        if sinkIndex != 0 { try host.spec.frameSink?.finish() }
    }

    private func ensureOpen() throws {
        guard !failed else {
            throw ToolingError.invalidArgument("headless stepper sink previously failed; further stepping is aborted")
        }
        guard !finished else { throw ToolingError.invalidArgument("Headless stepper is finished") }
        guard !stepping else { throw ToolingError.invalidArgument("Cannot start another step during a headless step") }
    }

    private func abortStep(_ error: Error) {
        if hasSinks { failed = true }
        // Submitted answers remain successful. The outstanding requests are
        // failed immediately because there may never be another frame.
        runtime.cancelFrameCaptures(.failed(String(describing: error)))
        runtime.cancelAfterPresented()
    }

    public func update(_ change: (inout State, inout Tx) -> Void) {
        RuneMultiWindow.withOpenedScope { runtime.update(at: virtualClock, change) }
    }

    public func resize(_ size: Vec2, scale: Float) throws {
        try ensureOpen()
        try HeadlessStepperConfig.checkSize(size, scale: scale)
        runtime.setViewport(size, pixelScale: scale)
        host.surfaceW = max(1, Int((size.x * max(0.5, scale)).rounded()))
        host.surfaceH = max(1, Int((size.y * max(0.5, scale)).rounded()))
        pixels = nil
        linear = nil
    }

    public func setRecordHistory(_ enabled: Bool) { recordHistory = enabled }
    public func clearTimingsHistory() { timingsHistory.removeAll() }

    public func exportTimingsJSON(pretty: Bool = false) -> String {
        let entries = timingsHistory.isEmpty ? (lastTimings.map { [$0] } ?? []) : timingsHistory
        return PassTimings.exportSeriesJSON(entries, pretty: pretty)
    }

    /// Render frame zero at time zero. Each subsequent frame advances by exactly 1/fps.
    @discardableResult
    public func stepFrame() throws -> PassTimings {
        try advance(to: started ? fixedTime(frameIndex + 1) : 0, index: started ? frameIndex + 1 : 0)
    }

    public func stepFrames(_ count: Int) throws -> [PassTimings] {
        guard count >= 0 else { throw ToolingError.invalidArgument("Negative frame count") }
        return try (0..<count).map { _ in try stepFrame() }
    }

    /// An explicit delta resets the fixed-step origin, so subsequent frames stay monotonic.
    @discardableResult
    public func stepBy(_ dt: Double) throws -> PassTimings {
        guard dt >= 0, dt.isFinite, (timeS + dt).isFinite else {
            throw ToolingError.invalidArgument("A finite, nonnegative step is required")
        }
        if !started {
            if dt <= 1e-12 { return try advance(to: 0, index: 0) }
            try intermediate(to: 0, index: 0)
        }
        let timing = try advance(to: timeS + dt, index: frameIndex + 1)
        resetOrigin()
        return timing
    }

    /// Seeking skips intermediate pixel readback unless a compositor or frame callback needs it.
    @discardableResult
    public func seekToFrame(_ target: UInt64) throws -> PassTimings {
        guard target >= frameIndex else { throw ToolingError.invalidArgument("Cannot seek backward") }
        if target == frameIndex { return try advance(to: timeS, index: target) }
        if !started { try intermediate(to: 0, index: 0) }
        while frameIndex < target - 1 {
            try intermediate(to: fixedTime(frameIndex + 1), index: frameIndex + 1)
        }
        return try advance(to: fixedTime(target), index: target)
    }

    @discardableResult
    public func seekToTime(_ target: Double) throws -> PassTimings {
        guard target.isFinite, target >= 0, target >= timeS - 1e-12 else {
            throw ToolingError.invalidArgument("A finite forward seek time is required")
        }
        let delta = target - timeS
        if delta <= 1e-12 { return try advance(to: timeS, index: frameIndex) }
        let intervals = (delta * fps + 1e-9).rounded(.down)
        guard let whole = UInt64(exactly: intervals), whole < UInt64.max - frameIndex else {
            throw ToolingError.invalidArgument("Seek exceeds the frame counter")
        }
        let lastWhole = frameIndex + whole
        let remainder = delta - Double(whole) / fps
        if whole > 0 && remainder <= 1e-9 { return try seekToFrame(lastWhole) }
        if !started { try intermediate(to: 0, index: 0) }
        while frameIndex < lastWhole {
            try intermediate(to: fixedTime(frameIndex + 1), index: frameIndex + 1)
        }
        let timing = try advance(to: target, index: lastWhole + 1)
        resetOrigin()
        return timing
    }

    public func readRGBABuffer() throws -> RGBAFrame {
        guard let pixels else {
            if started, gpu?.driver != nil, host.spec.frameSink == nil {
                throw ToolingError.invalidArgument(
                    "CPU pixel readback is unavailable when rendering directly into a zero-readback GpuFrameSink without a companion FrameSink, HDR encode pass, or shutter"
                )
            }
            throw ToolingError.invalidArgument("Step a frame before reading pixels")
        }
        return pixels
    }

    public func readLinearRGBABuffer() throws -> LinearRGBAFrame {
        if let linear { return linear }
        let frame = try readRGBABuffer()
        var raw = frame.bytes
        if renderedFormat == .bgra8Unorm || renderedFormat == .bgra8UnormSrgb {
            for i in stride(from: 0, to: raw.count, by: 4) { raw.swapAt(i, i + 2) }
        }
        let result = LinearRGBAFrame(width: frame.width, height: frame.height, rgba: frame.toLinearF32(),
                                     rawBytes: raw, format: renderedFormat)
        linear = result
        return result
    }

    public func stepAndReadRGBA() throws -> (RGBAFrame, PassTimings) {
        let timing = try stepFrame()
        return (try readRGBABuffer(), timing)
    }

    private func fixedTime(_ index: UInt64) -> Double {
        fixedOriginTime + Double(index - fixedOriginFrame) / fps
    }

    private func resetOrigin() {
        fixedOriginTime = timeS
        fixedOriginFrame = frameIndex
    }

    private func intermediate(to time: Double, index: UInt64) throws {
        // A compositor, observer or pending callback may force skipped steps
        // to render, but only the requested destination is delivered to sinks.
        if host.compositor != nil || host.reports != nil || runtime.hasPendingFrameCaptures
            || runtime.hasPendingAfterPresented {
            _ = try advance(to: time, index: index, intermediate: true)
            return
        }
        try ensureOpen()
        stepping = true
        defer { stepping = false }
        let target = max(virtualClock, time)
        do {
            try RuneMultiWindow.withOpenedScope {
                let (cap, _, _) = try capture(at: target)
                if runtime.hasPendingFrameCaptures || runtime.hasPendingAfterPresented {
                    var timing = PassTimings()
                    let (frame, _) = try draw(cap, at: target, deliver: false, timing: &timing)
                    if let frame { runtime.answerRenderedCaptures(frame, linear: linear?.rgba) }
                    runtime.submittedWithoutClock()
                }
            }
        } catch {
            abortStep(error)
            throw error
        }
        virtualClock = target
        publish(time, index: index)
    }

    private func publish(_ time: Double, index: UInt64) {
        started = true
        timeS = time
        frameIndex = index
    }

    private func capture(at time: Double) throws -> (HeadlessRunner.CapturedHeadlessFrame, Int, Bool) {
        try InputTime.withVirtualInput(true) { try captureOnVirtualClock(at: time) }
    }

    private func captureOnVirtualClock(at time: Double) throws -> (HeadlessRunner.CapturedHeadlessFrame, Int, Bool) {
        guard time.isFinite else { throw ToolingError.invalidArgument("Frame time overflow") }
        pixels = nil
        linear = nil
        host.drainSharedUpdates(at: time)
        try syncBlend()
        var cap = try host.captureFrame(at: time)
        let result = try host.settle(&cap, at: time, maxPasses: config.settlePasses)
        // Poll or a shared update may request a new blend mode. An explicit
        // capture format still wins, including for this very submission.
        try syncBlend()
        if let blend = cap.renderFrame?.srgbBlend, blend != runtime.srgbBlend {
            cap.renderFrame?.srgbBlend = runtime.srgbBlend
        }
        host.applyPlacement(at: time)
        if !started && config.runOnReady { host.onReady?(WindowHandle(key: host.windowKey)) }
        return (cap, result.passes, result.outcome?.ready ?? true)
    }

    private func syncBlend() throws {
        if let driver = gpu?.driver { try driver.reblend(runtime) }
        else if config.pixelFormat == .linearRGBA16F { runtime.setSrgbBlend(false) }
    }

    private func advance(to time: Double, index: UInt64, intermediate: Bool = false) throws -> PassTimings {
        try ensureOpen()
        stepping = true
        defer { stepping = false }
        do {
            return try renderStep(at: time, index: index, intermediate: intermediate)
        } catch {
            abortStep(error)
            throw error
        }
    }

    private func renderStep(at time: Double, index: UInt64, intermediate: Bool) throws -> PassTimings {
        let shutter = intermediate ? Shutter() : config.shutter ?? Shutter()
        exposure.clear()
        var total: PassTimings?
        for sub in 0..<shutter.samples {
            let instant = shutter.isActive ? shutter.sampleTime(from: time, sampleIndex: sub, fps: fps) : time
            let target = max(virtualClock, instant)
            let timing = try renderSample(at: target, index: index, deliver: !intermediate && !shutter.isActive)
            virtualClock = target
            started = true
            if total == nil { total = timing }
            else { total?.mergeSample(timing) }
            if shutter.isActive, let pixels {
                if sub == 0 || pixels.width != exposure.width || pixels.height != exposure.height {
                    exposure.begin(width: pixels.width, height: pixels.height)
                }
                if let linear, GpuCapturePlan.isHighDepth(linear.format) {
                    exposure.accumulateRaw(linear.rawBytes, format: linear.format,
                                           premultiplied: false, srgbBlend: false)
                } else {
                    exposure.accumulateRaw(pixels.bytes, format: .rgba8UnormSrgb, premultiplied: false, srgbBlend: false)
                }
            }
        }
        if exposure.sampleCount > 0 {
            let format = renderedFormat
            pixels = RGBAFrame(width: exposure.width, height: exposure.height, bytes: exposure.resolveSRGBA8())
            linear = LinearRGBAFrame(
                width: exposure.width, height: exposure.height,
                rgba: exposure.resolveLinearF32(premultiplied: false),
                rawBytes: exposure.resolveTargetBytes(format: format, premultiplied: false,
                                                      srgbBlend: runtime.srgbBlend),
                format: format
            )
            if !intermediate && hasSinks {
                try deliverCPU(at: time)
                if let driver = gpu?.driver {
                    try driver.uploadExposure(exposure, scale: scale, index: sinkIndex, time: time,
                                              transparent: host.transparent, straightBytes: linear?.rawBytes)
                    try driver.drain()
                }
                sinkIndex += 1
            }
        }
        var timing = total ?? PassTimings()
        timing.timeS = time
        timing.frameIndex = index
        publish(time, index: index)
        lastTimings = timing
        if recordHistory { timingsHistory.append(timing) }
        return timing
    }

    private func deliverCPU(at time: Double) throws {
        guard let sink = host.spec.frameSink else { return }
        guard let pixels else { throw OffscreenRenderError.capture("Missing CPU stepper pixels") }
        try sink.frame(CapturedFrame(width: pixels.width, height: pixels.height, scale: scale,
                                     index: sinkIndex, timeS: time, rgba: pixels.bytes))
    }

    private func renderSample(at time: Double, index: UInt64, deliver: Bool) throws -> PassTimings {
        try RuneMultiWindow.withOpenedScope {
            if let reports = host.reports {
                let scope = stages.enterFrame(reports)
                defer { scope.end(); reports.endAttempt(scope.savedAttempt) }
                reports.latchInput()
                return try executeFrame(at: time, index: index, deliver: deliver, scope: scope)
            }
            return try stages.withScopedStages(seq: index) {
                try executeFrame(at: time, index: index, deliver: deliver, scope: nil)
            }
        }
    }

    private func executeFrame(at time: Double, index: UInt64, deliver: Bool, scope: FrameStageScope?) throws -> PassTimings {
        spans.reset()
        let before = runtime.memo.cacheCounts
        let commits = runtime.viewCommitCount
        let allocations = renderer?.layerStats().allocations ?? 0
        let start = RuneExecutionContext.hostUptime
        let (cap, passes, settled) = try FrameStageEmitter.withStage(.runtime) { try capture(at: time) }
        let after = runtime.memo.cacheCounts
        var timing = PassTimings()
        timing.frameIndex = index
        timing.timeS = time
        timing.layoutMs = spans.layout.totalMs
        timing.paintMs = spans.paint.totalMs
        timing.settlePasses = passes
        timing.settled = settled
        timing.instanceCount = cap.renderFrame?.instances.count ?? cap.refScene?.primitives.count ?? 0
        timing.cacheCounts = FrameCacheCounts(
            memoHits: UInt32(clamping: after.hits &- before.hits),
            memoMisses: UInt32(clamping: after.misses &- before.misses),
            paintHits: UInt32(clamping: runtime.paintKeepLastKept),
            paintMisses: UInt32(clamping: runtime.paintKeepLastMisses)
        )
        let encodeStart = RuneExecutionContext.hostUptime
        timing.updateMs = (encodeStart - start) * 1000
        let (frame, draws) = try FrameStageEmitter.withStage(.encode) {
            try draw(cap, at: time, deliver: deliver, timing: &timing)
        }
        if let frame { runtime.answerRenderedCaptures(frame, linear: linear?.rgba) }
        timing.encodeMs = (RuneExecutionContext.hostUptime - encodeStart) * 1000
        let stats = renderer?.layerStats() ?? LayerStats()
        timing.extraPasses = stats.extraPasses
        timing.layerTargets = stats.targets
        timing.layerBytes = stats.bytes
        timing.layerAllocations = stats.allocations >= allocations ? stats.allocations - allocations : 0
        let otherMs = timing.passes.reduce(0) { $0 + $1.cpuMs }
        timing.passes.insert(RenderPassTiming(
            name: host.compositor == nil ? "frame" : "compositor",
            cpuMs: timing.encodeMs - otherMs, gpuMs: timing.gpuMs, passCount: draws + stats.extraPasses
        ), at: 0)
        if let frame {
            host.surfaceW = frame.width
            host.surfaceH = frame.height
            pixels = RGBAFrame(width: frame.width, height: frame.height, bytes: frame.rgba)
        } else if let target = cap.renderFrame {
            host.surfaceW = target.width
            host.surfaceH = target.height
        }
        if deliver && hasSinks {
            do { try deliverCPU(at: time) }
            catch {
                runtime.submittedWithoutClock()
                throw error
            }
            sinkIndex += 1
        }
        scope?.end()
        host.reports?.setCacheCounts(timing.cacheCounts)
        host.reports?.captureFastPaths(runtime: runtime, renderer: renderer)
        host.report(cap, at: time, drawCount: draws, commitsBefore: commits,
                    updateMs: timing.updateMs, encodeMs: timing.encodeMs)
        return timing
    }

    private func draw(
        _ cap: HeadlessRunner.CapturedHeadlessFrame, at time: Double, deliver: Bool, timing: inout PassTimings
    ) throws -> (Frame?, Int) {
        renderedFormat = gpu?.driver?.plan.renderFormat ?? (config.pixelFormat == .linearRGBA16F
            ? .rgba16Float : (runtime.srgbBlend ? OFFSCREEN_FORMAT : OFFSCREEN_FORMAT_LINEAR))
        if let gpu, let frame = cap.renderFrame {
            let (pixels, wide, draws) = try gpu.render(
                frame, runtime: runtime, compositor: host.compositor, format: renderedFormat,
                transparent: host.transparent, at: time, dt: Float(time - virtualClock),
                sinkIndex: deliver ? sinkIndex : nil, companion: host.spec.frameSink != nil, timing: &timing
            )
            linear = wide
            return (pixels, draws)
        }
        if config.pixelFormat == .linearRGBA16F {
            return try host.draw(cap, at: time, updateMs: timing.updateMs) { [self] scene, surfaces in
                let buffer = try RuneRef.renderPremultiplied(scene, surfaces: surfaces)
                linear = .halfFloat(width: scene.width, height: scene.height, premultiplied: buffer)
                return RuneRef.frame(fromPremultiplied: buffer, scene: scene)
            }
        }
        // The reference renderer returns straight RGBA.
        return try host.draw(cap, at: time, updateMs: timing.updateMs)
    }
}

private final class StageTimings {
    var layout = HeadlessStageSpan()
    var paint = HeadlessStageSpan()

    func reset() {
        layout = HeadlessStageSpan()
        paint = HeadlessStageSpan()
    }

    func observe(_ event: FrameStageEvent) {
        switch event.stage {
        case .layout: layout.record(event)
        case .paint: paint.record(event)
        default: break
        }
    }
}
