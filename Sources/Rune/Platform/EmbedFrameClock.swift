// crates/rune/src/platform/embed_frame.rs
/// Lent to the runtime for one embedded frame. A timeout before layout
/// leaves the last frame target untouched. A later miss keeps the step.
final class EmbedFrameClock {
    let clock = FrameClock()
    private var started: Double = 0
    private var running = false
    private var first = true
    private(set) var stepped = false
    private(set) var flushed = false
    private(set) var updateMilliseconds: Double = 0
    private(set) var acquisitionNanoseconds: UInt64 = 0

    /// Drawable-pool backpressure is reported by the acquire stage. It is
    /// neither CPU work nor time spent updating the app.
    func measureAcquire<T>(_ body: () -> T) -> T {
        let start = RuneExecutionContext.uptimeNanoseconds
        defer { acquisitionNanoseconds &+= RuneExecutionContext.uptimeNanoseconds &- start }
        return FrameStageEmitter.withStage(.acquire, body)
    }

    func cpuMicroseconds(elapsed: UInt64) -> UInt64 {
        (elapsed - min(elapsed, acquisitionNanoseconds)) / 1000
    }

    func begin(compositing: Bool) {
        started = RuneExecutionContext.hostUptime
        acquisitionNanoseconds = 0
        running = compositing
        stepped = false
        flushed = false
        updateMilliseconds = 0
    }

    func takeStep(at time: Double, animating: Bool) -> FrameClockStep? {
        guard !stepped else { return nil }
        stepped = true
        if first {
            clock.hold(at: time)
            first = false
        }
        return clock.frameStep(at: time, running: animating || running)
    }

    func didUpdate<State>(_ runtime: Runtime<State>, at time: Double) {
        guard stepped, !flushed else { return }
        flushed = true
        clock.recordStepStarts(runtime.scene.store.started())
        let wait = Double(acquisitionNanoseconds) / 1_000_000_000
        updateMilliseconds = max(0, RuneExecutionContext.hostUptime - started - wait) * 1000
        runtime.flushEmbeddedRequests(at: time)
    }

    var delta: Float { Float(clock.lastStep.total) }

    func submitted<State>(_ runtime: Runtime<State>, at time: Double?) {
        guard stepped else { return }
        // A display link may supply a future target. For a caller clock with
        // another epoch, only the elapsed work can count as an overrun.
        let done = time ?? (clock.lastTarget + max(0, RuneExecutionContext.hostUptime - max(started, clock.lastTarget)))
        clock.presented(runtime, done: done)
    }
}

extension EmbedFrameClock {
    /// A working Metal surface can finish layout and resolve its blend and
    /// copy requirements before taking a drawable. After exhausting retries
    /// first probe the surface, so a failed probe consumes no animation time.
    func presentLayer<Frame, Drawable>(
        health: EmbedSurfaceHealth,
        step: () -> Frame,
        unchanged: (_ frame: Frame) -> Bool = { _ in false },
        configure: (_ frame: Frame?, _ release: () -> Void) -> Bool,
        acquire: () -> AndroidSurfaceAcquire<Drawable>,
        present: (Frame, Drawable) -> EmbedPresentation
    ) -> EmbedPresentation {
        let frame: Frame
        if health == .gaveUp {
            guard configure(nil, {}) else { return .missed(.unconfigured) }
            var drawable: Drawable?
            switch measureAcquire(acquire) {
            case .ready(let value): drawable = value
            case .missed(let reason): return .missed(reason)
            }
            frame = FrameStageEmitter.withStage(.runtime, step)
            // Drop a probe drawable only when a configuration change really
            // requires replacing it. Never run the runtime a second time.
            guard configure(frame, { drawable = nil }) else { return .missed(.unconfigured, stepped: true) }
            if let drawable { return present(frame, drawable) }
        } else {
            frame = FrameStageEmitter.withStage(.runtime, step)
            // Opt-in hosts can prove the same pixels, format and blend only
            // on a healthy surface. Never skip a recovery probe above.
            if unchanged(frame) { return .unchanged }
            guard configure(frame, {}) else { return .missed(.unconfigured, stepped: true) }
        }
        switch measureAcquire(acquire) {
        case .ready(let drawable): return present(frame, drawable)
        case .missed(let reason): return .missed(reason, stepped: true)
        }
    }
}
