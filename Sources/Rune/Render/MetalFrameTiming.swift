#if canImport(Metal) && canImport(QuartzCore)
@preconcurrency import Metal
import QuartzCore

extension MetalRenderer: FrameGpuRenderer {
    var frameGpuTelemetry: WindowGpuTelemetry? {
        get { renderEngine.frameGpuTelemetry }
        set { renderEngine.frameGpuTelemetry = newValue }
    }

    public var hasGpuTimer: Bool { renderEngine.gpuFrameTimer != nil }
    var windowGpuTimer: GpuTimestampRing? { renderEngine.gpuFrameTimer }

    /// The command buffer's GPU interval includes all of its render passes.
    /// The completion callback only holds the generation-stamped slot, so a
    /// retired renderer can be released before the driver reports completion.
    @discardableResult
    public func beginGpuTimer(frameSeq: UInt64, deferEndToPostPass: Bool = false) -> Bool {
        guard !gpuTracker.isLost else { return false }
        if renderEngine.gpuFrameTimer == nil { renderEngine.gpuFrameTimer = GpuTimestampRing() }
        return renderEngine.gpuFrameTimer?.armFrame(frameSeq) != nil
    }

    public func resolveGpuTimer(_ buffer: MTLCommandBuffer) {
        renderEngine.resolveGpuTimer(buffer)
    }

    public var gpuTimerHasIdleSlot: Bool { windowGpuTimer?.hasIdleSlot ?? true }

    public func pollGpuTimerWithMode(_ mode: TimerPollMode) -> CompletedTimestamps {
        readGpuTimes(mode)
    }

    public func pollGpuTimer() -> CompletedTimestamps {
        if gpuTracker.isLost { releaseGpuTimer() }
        return renderEngine.gpuFrameTimer?.pollCompleted() ?? CompletedTimestamps()
    }

    public func abortGpuTimer() { renderEngine.gpuFrameTimer?.abortActive() }
    public func releaseGpuTimer() { renderEngine.gpuFrameTimer = nil }

    public func resetFrameDrawStats() {
        renderEngine.frameDraws.reset()
    }

    public func noteExtraDrawPass(passes: UInt32, draws: UInt32) {
        renderEngine.frameDraws.addPasses(passes)
        renderEngine.frameDraws.addDraws(draws)
    }

    public func takeFrameDrawStats() -> FrameDrawStats { renderEngine.frameDraws.take() }

    func gpuFrameMeta(layer: CAMetalLayer) -> GpuMeta {
        #if os(macOS)
        let paced = layer.displaySyncEnabled
        #else
        let paced = true
        #endif
        let name = GpuTextureFormat.allCases.first { $0.metalPixelFormat == layer.pixelFormat }?.rawValue
        let format = name.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? String(describing: layer.pixelFormat)
        return GpuMeta(adapterName: device.name, backend: "metal", driver: "Metal", surfaceFormat: format,
                       presentMode: paced ? "Fifo" : "Immediate",
                       frameLatency: UInt32(clamping: layer.maximumDrawableCount - 1),
                       forcesWholeFrames: FrameDamage.wholeFrames)
    }
}

extension RenderFrameEngine {
    func resolveGpuTimer(_ buffer: MTLCommandBuffer) {
        guard let timer = gpuFrameTimer else { return }
        guard buffer.status == .notEnqueued || buffer.status == .enqueued else {
            timer.abortActive()
            return
        }
        guard let ticket = timer.onSubmitted(deferResolve: true) else { return }
        buffer.addCompletedHandler { completed in
            let start = completed.gpuStartTime
            let end = completed.gpuEndTime
            let value = completed.status == .completed && start > 0 && end >= start
                ? gpuMicroseconds((end - start) * 1_000_000) : nil
            timer.complete(ticket, gpuUs: value)
        }
    }
}
#endif
