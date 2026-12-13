#if canImport(CRuneGL)
import CRuneGL

/// One timestamp pair per measured frame. Disjoint timer queries invalidate
/// every interval still queued on the context.
final class GLFrameTimer {
    private var queries: OpaquePointer?
    let ring = GpuTimestampRing()
    private var pending = [GpuTimestampRing.Ticket?](repeating: nil, count: GPU_TIMER_SLOTS)
    private var active: GpuTimestampRing.Ticket?

    init?(resolve: RuneGLResolve) {
        guard let queries = rune_gl_frame_timer_open(resolve) else { return nil }
        self.queries = queries
    }

    func begin(_ frameSeq: UInt64) -> Bool {
        abort()
        guard let queries, let ticket = ring.armFrame(frameSeq) else { return false }
        guard rune_gl_timer_begin(queries) != 0 else {
            ring.abortActive()
            return false
        }
        active = ticket
        return true
    }

    // A failed present can discard a resolved ticket while the GL query
    // is still in flight. Tag the generation as well as the four-slot index.
    private static func label(_ ticket: GpuTimestampRing.Ticket) -> UInt32 {
        (UInt32(truncatingIfNeeded: ticket.generation) << 2) | UInt32(ticket.index)
    }

    func resolve() {
        guard let queries, let active else { return }
        guard rune_gl_timer_mark(queries, Self.label(active)) != 0 else {
            abort()
            return
        }
        rune_gl_timer_end(queries)
        pending[active.index] = ring.onSubmitted(deferResolve: false)
        self.active = nil
    }

    func abort() {
        if active != nil { rune_gl_timer_cancel(queries) }
        active = nil
        ring.abortActive()
    }

    func poll() -> CompletedTimestamps? {
        guard let queries else { return nil }
        // No callbacks need driving on an empty ring. Still drain stale
        // query labels left by an aborted swap before reusing their slots.
        if !ring.hasInFlightWork && !pending.contains(where: { $0 != nil }) {
            return ring.pollCompleted()
        }
        var interval = RuneGLTimerInterval()
        for _ in 0..<GPU_TIMER_SLOTS {
            let n = rune_gl_timer_read(queries, 0, &interval, 1)
            if n == 0 { break }
            guard n == 1 else { return nil }
            let index = Int(interval.label & 3)
            guard let ticket = pending[index], Self.label(ticket) == interval.label else { continue }
            pending[index] = nil
            ring.complete(ticket, gpuUs: gpuMicroseconds(interval.milliseconds * 1_000))
        }
        return ring.pollCompleted()
    }

    func close(current: Bool) {
        guard let queries else { return }
        if current { rune_gl_timer_close(queries) }
        else { rune_gl_timer_abandon(queries) }
        self.queries = nil
    }

    deinit { close(current: false) }
}

extension PortableGLRenderer: FrameGpuRenderer {
    var hasGpuTimer: Bool { gpuFrameTimer != nil }
    var windowGpuTimer: GpuTimestampRing? { gpuFrameTimer?.ring }

    func beginGpuTimer(frameSeq: UInt64, deferEndToPostPass: Bool = false) -> Bool {
        guard handle != nil, !gpuTracker.isLost, !gpuTimerUnsupported else { return false }
        if gpuFrameTimer == nil {
            gpuFrameTimer = GLFrameTimer(resolve: resolver)
            gpuTimerUnsupported = gpuFrameTimer == nil
        }
        return gpuFrameTimer?.begin(frameSeq) == true
    }

    func resolveGpuTimer() {
        if gpuTracker.isLost { releaseGpuTimer() }
        else { gpuFrameTimer?.resolve() }
    }

    func pollGpuTimer() -> CompletedTimestamps {
        guard let timer = gpuFrameTimer else { return CompletedTimestamps() }
        guard handle != nil, !gpuTracker.isLost, let result = timer.poll() else {
            releaseGpuTimer()
            return CompletedTimestamps()
        }
        return result
    }

    func abortGpuTimer() {
        if gpuTracker.isLost { releaseGpuTimer() }
        else { gpuFrameTimer?.abort() }
    }

    func releaseGpuTimer() {
        gpuFrameTimer?.close(current: handle != nil && !gpuTracker.isLost)
        gpuFrameTimer = nil
    }

    func resetFrameDrawStats() {
        extraFrameDraws.reset()
        rune_gl_reset_frame_draw_stats(handle)
    }

    func noteExtraDrawPass(passes: UInt32, draws: UInt32) {
        extraFrameDraws.addPasses(passes)
        extraFrameDraws.addDraws(draws)
    }

    func takeFrameDrawStats() -> FrameDrawStats {
        let stats = rune_gl_take_frame_draw_stats(handle)
        extraFrameDraws.addPasses(UInt32(stats.render_passes))
        extraFrameDraws.addDraws(UInt32(stats.draw_calls))
        return extraFrameDraws.take()
    }

    func gpuFrameMeta(paced: Bool, frameLatency: UInt32) -> GpuMeta {
        GpuMeta(adapterName: adapter.device, backend: "gl", driver: adapter.vendor ?? "",
                driverInfo: adapter.version ?? "", surfaceFormat: "Rgba8Unorm",
                presentMode: paced ? "AutoVsync" : "AutoNoVsync", frameLatency: frameLatency,
                forcesWholeFrames: wholeFramesReason != nil || FrameDamage.wholeFrames)
    }
}
#endif
