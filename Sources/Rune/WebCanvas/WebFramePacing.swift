import Foundation

/// Stronger requests include the work of the weaker ones. The page drains
/// this after submission or an idle poll, outside the Wasm scene transfer.
enum WebCanvasTrim: Int32 {
    case none, cold, active, idle, all

    init(_ effect: WindowRestMachine.Effect) {
        switch effect {
        case .trimUnused: self = .active
        case .giveBackUnused: self = .idle
        case .giveBackAll: self = .all
        }
    }
}

/// One display clock per canvas. Deadlines, browser event stamps and the
/// runtime clock are seconds from this canvas's creation, never Unix time.
@MainActor
final class WebFramePacing {
    var cap: FrameCap
    var rest = WindowRestMachine()
    var frameStart: Double = 0
    var requested = false
    var quietOrigin: QuietOrigin?
    var trimCanvas: ((WindowRestMachine.Effect) -> Bool)?
    private var pendingTrim = WebCanvasTrim.none
    private(set) var coveredTrimDeadline: Double?
    var coveredWork = false
    var initialCoveredPoll = false

    /// Active covered work arms one maintenance wake. A timer firing only
    /// for the trim consumes that wake without making the canvas periodic.
    func coveredTrimDue(at now: Double, work: Bool) -> Bool {
        let due = coveredTrimDeadline.map { now >= $0 } ?? false
        if due || coveredTrimDeadline == nil {
            coveredTrimDeadline = work ? now + WindowRestMachine.sustainedTrimAfter : nil
        }
        return due
    }

    func reveal() {
        coveredTrimDeadline = nil
        initialCoveredPoll = false
        coveredWork = false
    }

    func requestTrim(_ trim: WebCanvasTrim) {
        if trim.rawValue > pendingTrim.rawValue { pendingTrim = trim }
    }

    func takeTrim() -> WebCanvasTrim {
        defer { pendingTrim = .none }
        return pendingTrim
    }

    init(settings: SharedWindowSettings) {
        cap = FrameCap(ambientFps: settings.ambientFps, unfocusedFps: settings.unfocusedFps)
    }

    func clear() {
        requested = false
        quietOrigin = nil
        cap.resetTiming()
    }

    func delay(_ runtimeDelay: Double, at now: Double) -> Double {
        let due = requested ? now : now + runtimeDelay
        let plan = WebMath.planCanvasWakeWithCap(.idle, hidden: false, suspended: false,
            runtimeDeadline: due.isFinite ? due : nil, capDeadline: cap.deadline(now),
            restDeadline: rest.deadline, capNextAllowed: cap.nextAllowed(at: now), elapsed: now, polledAt: now)
        switch plan {
        case .requestRedraw: return 0
        case .waitOnly: return .infinity
        case .waitUntil(let deadline): return max(0, deadline - now)
        }
    }

    /// A force draw creates a new backing surface. Its contents must be
    /// supplied immediately, even inside a frame cap.
    func admit(force: Bool, pending: Bool, at now: Double) -> Bool {
        guard force || pending || requested || cap.takeDue(now) else { return false }
        if !force, case .defer = cap.request(at: now) {
            requested = true
            return false
        }
        requested = false
        frameStart = now
        return true
    }
}

extension WebAppHost {
    /// Maintenance does not count as input or a request to present. A rest
    /// hook can schedule timers even when its return value is false.
    @discardableResult
    func stepBrowserRest(_ event: WindowRestMachine.Event, at now: Double) -> Bool {
        var needsFrame = false
        for effect in browserPacing.rest.step(event) {
            if applyBrowserRest(effect, at: now) { needsFrame = true }
        }
        return needsFrame
    }

    @discardableResult
    func applyBrowserRest(_ effect: WindowRestMachine.Effect, at now: Double) -> Bool {
        let result = runtime.trimForWindowRest(effect, at: now)
        browserPacing.requestTrim(WebCanvasTrim(effect))
        let dropped = browserPacing.trimCanvas?(effect) == true
        if dropped {
            runtime.residentCacheTracker.clear()
            runtime.markNeedsCommit()
        }
        if result.ranHook {
            finishBrowserRequests()
            runtime.schedulePendingWakes(from: now)
        }
        let changed = inCanvas?.trimChildren(effect, at: now) == true
        if dropped || changed || runtime.isStale || runtime.hasPendingActions || runtime.hasPendingInput {
            presentation.touch.markFull()
            presentation.lastPresented = nil
            return true
        }
        return false
    }

    func enterCoveredCanvas(at now: Double) {
        let pending = browserPacing.cap.deferred || browserPacing.requested
        browserPacing.clear()
        let changed = stepBrowserRest(.unseen, at: now)
        if pending || changed { WebMath.stepWebRaf(&canvasRaf, event: .coveredDirty) }
    }

    func finishBrowserColdTrim(framed: Bool) {
        runtime.finishWindowColdTrim(framed: framed) {
            _ = browserPacing.trimCanvas?(.trimUnused)
            browserPacing.requestTrim(.cold)
        }
    }

    func noteBrowserPresentation(submitted: Double) {
        let now = browserPacing.frameStart
        browserPacing.cap.notePresented(frameStart: now, submitted: submitted)
        if stepBrowserRest(.woke(now: now), at: now) { browserPacing.requested = true }
        stepBrowserRest(.drew(now: now, lowMemory: false), at: now)
    }

    /// Service a timer or an AppHandle wake before requesting rAF. A poll
    /// that leaves the scene unchanged must not acquire a drawable.
    func prepareBrowserWake(at now: Double, runtimeDue: Bool, inputPending: Bool) {
        guard isWindowVisible, !terminalLatch.failed else { return }
        defer { finishBrowserColdTrim(framed: false) }
        let needsFrame = stepBrowserRest(.woke(now: now), at: now)
        let due = browserPacing.cap.takeDue(now)
        var polled: Bool?
        if !due && !needsFrame && !inputPending && !browserPacing.requested {
            if appWakeGate.isPending {
                polled = pollBrowserApp(at: now)
            } else if runtimeDue, compositor?.isAnimating != true, inCanvas?.wantsRedraw != true,
                      runtime.nativeViewState?.inbox.isEmpty != false,
                      MainQueueDispatcher.shared.pendingCount == 0,
                      let stale = runtime.restingWake(at: now) {
                finishBrowserRequests()
                let urgent = runtime.takeUrgentFrame()
                if urgent { browserPacing.cap.armUrgent() }
                // A timer can publish paint-only geometry without changing the
                // view. Let the requested frame consume that poll exactly once.
                let draw = stale || urgent || runtime.isStale || runtime.hasPendingActions || runtime.livePending
                runtime.restingWakeFrame(draw)
                if draw { browserPacing.quietOrigin = .timer }
                polled = draw
            }
        }
        if runtime.takeUrgentFrame() { browserPacing.cap.armUrgent() }
        let decision = WebMath.decideWebTimerWake(capDue: due, restNeedsRedraw: needsFrame,
            runtimeDue: runtimeDue || inputPending || polled == true, restingPoll: polled)
        switch decision {
        case .noRedraw: break
        case .requestRedrawUncapped:
            browserPacing.cap.clearDeferred()
            browserPacing.requested = true
        case .requestRedrawCapped:
            browserPacing.requested = true
            if browserPacing.cap.nextAllowed(at: now) != nil { _ = browserPacing.cap.request(at: now) }
        }
    }

    private func pollBrowserApp(at now: Double) -> Bool {
        // Clear before draining. A wake produced by one of these closures
        // belongs to the next turn and must survive this one.
        appWakeGate.clear()
        let work = takeWebAppUpdates(at: now)
        let updates = work?.orderedUpdates.isEmpty == false
        let explicit = work?.woken == true
        if work?.urgent == true { browserPacing.cap.armUrgent() }
        let hostChanged = MainQueueDispatcher.shared.pendingCount > 0 || inCanvas?.wantsRedraw == true ||
            work?.hotDidDrain == true || work?.urgent == true || work?.shares.isEmpty == false ||
            runtime.nativeViewState?.inbox.isEmpty == false || runtime.hasPendingAfterPresented ||
            runtime.hasPendingFrameCaptures || runtime.hasPendingSubtreeCaptures || runtime.hasCaptureAnswers
        let changed = work?.changedByUpdates == true || runtime.isStale || runtime.hasPendingInput ||
            runtime.hasPendingActions || runtime.livePending || runtime.hasPendingWindowFrame
        let plan = WebMath.planWebAppWake(WebAppWakeInput(hostChanged: hostChanged, hadUpdates: updates,
            updatesChanged: changed, explicitWake: explicit, compositorAnimating: compositor?.isAnimating == true))
        switch plan {
        case .quietNoOp:
            finishBrowserRequests()
            runtime.schedulePendingWakes(from: now)
            return false
        case .tryQuietAppPoll:
            guard let frame = runtime.appWake(at: now) else { return true }
            finishBrowserRequests()
            if frame { browserPacing.quietOrigin = .app }
            return frame
        case .redraw(let invalidate):
            if invalidate { runtime.markNeedsCommit() }
            presentation.touch.markFull()
            return true
        }
    }
}
