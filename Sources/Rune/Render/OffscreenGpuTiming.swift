/// Optional per-frame counters and device measurements. Offscreen captures
/// place the final marker before the host readback, just like live submissions.
extension OffscreenGPURenderer {
    private var timingRenderer: (any FrameGpuRenderer)? {
        #if canImport(Metal) && canImport(QuartzCore)
        return metal
        #elseif canImport(CRuneOffscreenGL) && canImport(CRuneGL)
        return gl
        #else
        return nil
        #endif
    }

    private func makeTimingContextCurrent() -> Bool {
        #if !canImport(Metal) && canImport(CRuneOffscreenGL)
        do { try context.makeCurrent() }
        catch { return false }
        #endif
        return true
    }

    public var hasGpuTimer: Bool { timingRenderer?.hasGpuTimer == true }

    /// Returns false without waiting if all four slots are in flight or
    /// the active backend does not expose a suitable timestamp clock.
    @discardableResult
    public func beginGpuTimer(frameSeq: UInt64, deferEndToPostPass: Bool = false) -> Bool {
        guard makeTimingContextCurrent() else { return false }
        return timingRenderer?.beginGpuTimer(frameSeq: frameSeq, deferEndToPostPass: deferEndToPostPass) == true
    }

    /// An unallocated timer has room for its first frame.
    public var gpuTimerHasIdleSlot: Bool { timingRenderer?.windowGpuTimer?.hasIdleSlot ?? true }

    public func pollGpuTimer() -> CompletedTimestamps { pollGpuTimerWithMode(.pollDevice) }

    /// Harvesting completion signals leaves the caller's current GL context
    /// untouched and does not invoke any driver operation.
    public func pollGpuTimerWithMode(_ mode: TimerPollMode) -> CompletedTimestamps {
        guard let renderer = timingRenderer, renderer.hasGpuTimer,
              mode == .harvestSignalsOnly || makeTimingContextCurrent() else { return CompletedTimestamps() }
        return renderer.readGpuTimes(mode)
    }

    public func abortGpuTimer() {
        guard hasGpuTimer, makeTimingContextCurrent() else { return }
        timingRenderer?.abortGpuTimer()
    }

    public func releaseGpuTimer() {
        guard hasGpuTimer, makeTimingContextCurrent() else { return }
        timingRenderer?.releaseGpuTimer()
    }

    public func resetFrameDrawStats() { timingRenderer?.resetFrameDrawStats() }

    public func noteExtraDrawPass(passes: UInt32, draws: UInt32) {
        timingRenderer?.noteExtraDrawPass(passes: passes, draws: draws)
    }

    public func takeFrameDrawStats() -> FrameDrawStats {
        timingRenderer?.takeFrameDrawStats() ?? FrameDrawStats()
    }
}
