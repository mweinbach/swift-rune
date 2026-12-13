extension FrameReports {
    /// Keep all delivery paths on one host instance. In particular, stage
    /// callbacks and encoded callbacks must share the same observation slot.
    convenience init(
        app: App<State>, windowKey: String? = nil, drawnInterval: Double = 0.1
    ) {
        let host = HostObservability(WindowObservability(
            onFrameStage: app.onFrameStageHook, onFrameStageGate: app.onFrameStageGate,
            onFrameObservation: app.onFrameObservationHook, onFrameObservationGate: app.onFrameObservationGate,
            onWindowKey: app.onWindowKeyHook, onWindowFocus: app.onWindowFocusHook
        ), windowKey: windowKey)
        self.init(onFrameEncoded: app.onFrameEncodedHook, onFrameDrawn: app.onFrameDrawnHook,
                  onInspectDrawn: app.onFrameInspectHook, drawnInterval: drawnInterval, windowKey: windowKey,
                  trackSequence: app.onFramePresentedHook != nil || host.wantsStages,
                  observation: host.observationSlot)
        self.host = host
        if let presented = app.onFramePresentedHook {
            presentations = FramePresentReports(onFramePresented: presented, windowKey: windowKey)
        }
    }

    convenience init(spec: AppWindowSpec<State>, drawnInterval: Double = 0.1) {
        let host = HostObservability(WindowObservability(
            onFrameStage: spec.onFrameStage, onFrameStageGate: spec.onFrameStageGate,
            onFrameObservation: spec.onFrameObservation, onFrameObservationGate: spec.onFrameObservationGate,
            onWindowKey: spec.onWindowKey, onWindowFocus: spec.onWindowFocus
        ), windowKey: spec.key)
        self.init(onFrameEncoded: spec.onFrameEncoded, onFrameDrawn: spec.frameDrawnUpdate,
                  onInspectDrawn: spec.onFrameDrawn, drawnInterval: drawnInterval, windowKey: spec.key,
                  trackSequence: spec.onFramePresented != nil || host.wantsStages,
                  observation: host.observationSlot)
        self.host = host
        if let presented = spec.onFramePresented {
            presentations = FramePresentReports(onFramePresented: presented, windowKey: spec.key)
        }
    }

    static func forApp(_ app: App<State>, windowKey: String? = nil, drawnInterval: Double = 0.1) -> FrameReports? {
        guard app.onFrameEncodedHook != nil || app.onFrameDrawnHook != nil || app.onFrameInspectHook != nil
                || app.onFrameStageHook != nil || app.onFrameObservationHook != nil || app.onFramePresentedHook != nil
                || app.onWindowKeyHook != nil || app.onWindowFocusHook != nil else { return nil }
        return FrameReports(app: app, windowKey: windowKey, drawnInterval: drawnInterval)
    }

    static func forSpec(_ spec: AppWindowSpec<State>, drawnInterval: Double = 0.1) -> FrameReports? {
        guard spec.onFrameEncoded != nil || spec.frameDrawnUpdate != nil || spec.onFrameDrawn != nil
                || spec.onFrameStage != nil || spec.onFrameObservation != nil || spec.onFramePresented != nil
                || spec.onWindowKey != nil || spec.onWindowFocus != nil else { return nil }
        return FrameReports(spec: spec, drawnInterval: drawnInterval)
    }

    var needsRecord: Bool { !isInactive || onFrameDrawn != nil }

    func note(_ event: ScriptStep.Action, focused: Bool) {
        switch event {
        case .windowFocus(let focused):
            host?.reportFocus(focused)
            if !focused { clearInput() }
        case .keyDown, .keyRepeat, .keyUp, .shortcut:
            let repeated = if case .keyRepeat = event { true } else { false }
            let pressed = if case .keyUp = event { false } else { true }
            noteInputNow()
            host?.reportKey(pressed: pressed, isRepeat: repeated, hasFocus: focused)
        case .physical(let physical), .physicalKey(let physical, _, _):
            noteInputNow()
            if case let .key(_, _, pressed, repeated, _, _) = physical {
                host?.reportKey(pressed: pressed, isRepeat: repeated, hasFocus: focused)
            }
        case .move, .pointerLeave, .pointerMotion, .down, .up, .menu, .paste, .ime, .scroll,
             .wheel, .magnify, .rotate, .smartMagnify, .fling, .dragFiles, .dropFiles, .dragFilesLeave:
            noteInputNow()
        default:
            break
        }
    }
}

/// The redraw boundary includes submission, but excludes observer callbacks
/// and the user's follow-up update. Closing it first also releases handlers
/// lent to a nested redraw by a display-link scope.
protocol WindowFrameTiming: AnyObject {
    var gpuObservationTarget: (epoch: UInt64, seq: UInt64)? { get }
    var measuredRenderer: (any FrameGpuRenderer)? { get set }
    func latchInput()
    func suspend()
    func resume()
    func skipped(_ reason: FrameSkip)
    func missed(_ reason: SurfaceMissed)
    func unchanged(presentsAt: Double?)
    func end()
}

final class FrameRedraw<State>: WindowFrameTiming {
    private let reports: FrameReports<State>?
    var gpuObservationTarget: (epoch: UInt64, seq: UInt64)? { reports?.obsFastPathTarget }
    weak var measuredRenderer: (any FrameGpuRenderer)?
    private let scope: FrameStageScope?
    private let live: LiveFrameLog.Frame?
    private let mask: StageScopeGuard?
    private let before: (hits: UInt64, misses: UInt64)?
    private var finished = false
    private var ended = false
    let start: Double
    let commitsBefore: Int

    init?(_ reports: FrameReports<State>?, runtime: Runtime<State>, liveWindow: Bool = false) {
        let sample = liveWindow ? LiveFrameLog.current?.begin(runtime) : nil
        guard sample != nil || reports?.needsRecord == true || FrameStageEmitter.isActive else { return nil }
        live = sample
        self.reports = reports
        self.start = RuneExecutionContext.hostUptime
        self.commitsBefore = runtime.viewCommitCount
        if let sample {
            // scopeStages copies the timer into its per-attempt sink. Restore
            // the owner's timer before lending any hooks to a nested redraw.
            let host = reports?.host ?? HostObservability()
            let saved = host.timer
            host.timer = { event in
                sample.event(event)
                saved?(event)
            }
            scope = host.enterFrame(reports ?? FrameReports<State>())
            host.timer = saved
            mask = nil
        } else if let reports, let host = reports.host {
            scope = host.enterFrame(reports)
            mask = nil
        } else {
            scope = nil
            mask = FrameStageEmitter.maskOuterScope()
        }
        before = reports?.wanted == true ? runtime.memo.cacheCounts : nil
    }

    /// Called immediately before the runtime consumes pending input.
    func latchInput() { reports?.latchInput() }
    func suspend() {
        scope?.suspend()
        if let live { live.log.deactivate(live) }
    }
    func resume() {
        if let live { live.log.activate(live) }
        scope?.resume()
    }

    func finish(_ runtime: Runtime<State>, renderer: (any FrameUploadStatistics)? = nil, moving: Bool = false) {
        guard !finished else { return }
        let measured = measuredRenderer
        measuredRenderer = nil
        close()
        live?.finish(runtime, moving: moving)
        guard let reports else { return }
        if let before {
            let after = runtime.memo.cacheCounts
            reports.setCacheCounts(FrameCacheCounts(
                memoHits: UInt32(clamping: after.hits &- before.hits),
                memoMisses: UInt32(clamping: after.misses &- before.misses),
                paintHits: UInt32(clamping: runtime.paintKeepLastKept),
                paintMisses: UInt32(clamping: runtime.paintKeepLastMisses)
            ))
        }
        if let measured { measured.frameGpuTelemetry?.deliver(measured, reports: reports) }
        reports.captureFastPaths(runtime: runtime, renderer: renderer)
    }

    func missed(_ reason: SurfaceMissed) {
        guard !finished else { return }
        close()
        live?.log.missed(reason)
        reports?.skipped(FrameSkip(reason))
    }

    func skipped(_ reason: FrameSkip) {
        guard !finished else { return }
        close()
        switch reason {
        case .covered: live?.log.missed(.occluded)
        case .timeout: live?.log.missed(.timeout)
        case .surface: live?.log.missed(.outdated)
        }
        reports?.skipped(reason)
    }

    func unchanged(presentsAt: Double?) {
        guard !finished else { return }
        close()
        reports?.unchanged(presentsAt: presentsAt)
    }

    func close() {
        if let measuredRenderer {
            measuredRenderer.frameGpuTelemetry?.abort(measuredRenderer)
            self.measuredRenderer = nil
        }
        finished = true
        scope?.end()
        mask?.end()
        if let live { live.log.deactivate(live) }
    }

    func end() {
        guard !ended else { return }
        ended = true
        close()
        if let scope { reports?.endAttempt(scope.savedAttempt) }
    }

    deinit { end() }
}
