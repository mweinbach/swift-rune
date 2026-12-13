import Foundation
import RuneMotion

extension Runtime {
    /// Fixed 60 Hz timer floor matching `crate::window::TIMER_FRAME` (`1 / 60` s).
    public static var timerFrameInterval: Double {
        1.0 / 60.0
    }

    /// Host wall time elapsed since `wallStart` (`Runtime::wall_clock`), or `nil` headless.
    internal func wallClock() -> Double? {
        wallStart.map { RuneExecutionContext.hostUptime - $0 }
    }

    /// Current logical clock in seconds: real elapsed wall clock when driven by `wallStart`,
    /// otherwise the virtual headless `currentTime` (`Runtime::now_clock`).
    public func nowClock() -> Double {
        wallClock() ?? currentTime
    }

    /// Native input arrives between frames. Convert its monotonic stamp to the
    /// window clock while preserving an explicitly stepped virtual timeline.
    func inputClock(at now: Double) -> Double {
        guard let wallStart else { return now }
        return max(0, (InputTime.arrival() ?? RuneExecutionContext.hostUptime) - wallStart)
    }

    /// Shifts `wallStart` backward by `seconds` so elapsed wall time moves forward deterministically.
    public func advanceWallStart(by seconds: Double) {
        if let start = wallStart {
            wallStart = start - seconds
        }
    }

    /// Native surface frame counts when attached to a live view (`Runtime::surface_stats`), or `nil` headless.
    public func surfaceStats() -> SurfaceStats? {
        surfaceMeter?.currentStats().aged(at: ProcessInfo.processInfo.systemUptime)
    }

    /// When the timer poll that stands for the current frame ran, or `currentTime` (`Runtime::polled_at`).
    public func polledAt() -> Double {
        timerWake.takenPolledAt ?? currentTime
    }

    /// Earliest scheduled wake on the unscaled app clock (`Runtime::logical_wake_deadline`).
    internal func logicalWakeDeadline() -> Double? {
        // An instant scroll's hold draws nothing until it ends: wake for the one frame that
        // resolves hover then (`frame.rs` `wake_for_clock(hold_wake)`).
        [
            pollWakeDeadline(),
            clipboardRouting.pastes.deadline,
            slackHoldWakeDeadline,
            revealWakeDeadline,
            livePulseDeadline(at: currentTime),
            nextLoopWakeDeadline(after: currentTime),
            scrollNudgeWakeDeadline(after: currentTime),
            caretBlinkWakeDeadline(),
        ]
        .compactMap { $0 }.min()
    }

    /// Next due timer deadline scheduled by `Tx.wakeAfter` (`Runtime::poll_wake_deadline`).
    public func pollWakeDeadline() -> Double? {
        nextTimerWake(includingPending: false)
    }

    /// Next frame deadline requested by active motion cadences (`Runtime::motion_wake_deadline`).
    public func motionWakeDeadline() -> Double? {
        [nextLoopWakeDeadline(after: currentTime), revealWakeDeadline, scrollHoldWake,
         slackHoldWakeDeadline, livePulseDeadline(at: currentTime), caretBlinkWakeDeadline()].compactMap { $0 }.min()
    }

    /// Next headless substep deadline before `target` when `frameStep`/`frameSplit` spans timer wakes (`Runtime::timer_step`).
    internal func nextTimerStepDeadline(before target: Double) -> Double? {
        guard let deadline = logicalWakeDeadline() else { return nil }
        let at = max(deadline, currentTime + Self.timerFrameInterval)
        return at < target ? at : nil
    }

    /// Schedules a direct deadline in `scheduledWakeDeadlines` (`Runtime::wake_at`, `2d480018f`).
    /// Non-finite deadlines never wake; enormous finite deadlines clamp to 1 year from `currentTime`.
    @_disfavoredOverload
    public func wakeAt(_ due: Double) { wakeAt(due, file: #fileID, line: #line) }

    public func wakeAt(_ due: Double, file: StaticString = #fileID, line: UInt = #line) {
        guard let delay = Tx.wakeDelay(due: due, clock: currentTime) else { return }
        LiveFrameLog.current?.waker(wait: delay, file: file, line: line)
        scheduleWakes(from: currentTime, delays: [delay])
    }

    /// Schedules `delays` relative to `base` into sorted, deduplicated `scheduledWakeDeadlines` (`Runtime::schedule_wakes_from`).
    public func scheduleWakes(from base: Double, delays: [Double]) {
        guard base.isFinite else { return }
        for delay in delays where delay.isFinite {
            let clamped = min(max(0.0, delay), Tx.maxWakeDelaySeconds)
            let deadline = base + clamped
            guard deadline.isFinite else { continue }
            if let existingIdx = scheduledWakeDeadlines.firstIndex(where: { $0 >= deadline }) {
                if scheduledWakeDeadlines[existingIdx] != deadline {
                    scheduledWakeDeadlines.insert(deadline, at: existingIdx)
                }
            } else {
                scheduledWakeDeadlines.append(deadline)
            }
        }
    }

    /// Promotes any queued out-of-frame `wakeAfter` delays relative to `nowClock()` (`Runtime::schedule_pending_wakes`).
    public func schedulePendingWakes() {
        schedulePendingWakes(from: nowClock())
    }

    internal func schedulePendingWakes(from base: Double) {
        promoteKeyedWakes(at: base)
        guard !pendingUpdateWakes.isEmpty else { return }
        let delays = pendingUpdateWakes.map(\.delay)
        pendingUpdateWakes.removeAll(keepingCapacity: true)
        scheduleWakes(from: base, delays: delays)
    }

    internal func promotePendingWakes(at now: Double) {
        promoteKeyedWakes(at: now)
        if !pendingUpdateWakes.isEmpty {
            let delays = pendingUpdateWakes.map(\.delay)
            pendingUpdateWakes.removeAll(keepingCapacity: true)
            scheduleWakes(from: now, delays: delays)
        }
        if !pendingFrameWakes.isEmpty {
            let delays = pendingFrameWakes.map(\.delay)
            pendingFrameWakes.removeAll(keepingCapacity: true)
            scheduleWakes(from: now, delays: delays)
        }
    }

    internal func beginFrameTimers(at now: Double) -> (due: Bool, alreadyPolled: Bool) {
        deliverAfterPresentedAnswers(at: now)
        deliverFrameLandings(at: now)
        let spellInput = FrameStageEmitter.begin(.input, when: fieldSpelling.watch != nil)
        if fieldSpelling.watch?.path != focusedPath {
            fieldSpelling.watch = nil
        } else if let until = fieldSpelling.watch?.wakeAt, now >= until {
            _ = fieldSpelling.watch?.tick(now: now)
        }
        spellInput.end()
        if case .followUp = timerWake.state {
            return (false, timerWake.framePolled(due: false))
        }
        let due = pollWakeDeadline().map { now >= $0 } ?? false
        let alreadyPolled = timerWake.framePolled(due: due)
        drainDueWakeDeadlines(through: now)
        return (due, alreadyPolled)
    }

    /// Window callbacks may have queued timers after paint. Covered windows only wake to run those timers.
    internal func windowWakeDeadline(covered: Bool) -> Double? {
        schedulePendingWakes(from: currentTime)
        return covered ? pollWakeDeadline() : wakeDeadline()
    }

    internal func drainDueWakeDeadlines(through now: Double) {
        textSystem.maskCacheFrame(false)
        keyedWakeSchedule.drain(through: now)
        if wallWakes.drain(through: now) { markNeedsCommit() }
        guard let firstFuture = scheduledWakeDeadlines.firstIndex(where: { $0 > now }) else {
            scheduledWakeDeadlines.removeAll(keepingCapacity: true)
            return
        }
        if firstFuture > 0 {
            scheduledWakeDeadlines.removeFirst(firstFuture)
        }
    }

    /// Build stale content before showing a window fitted on either axis (`Runtime::build_for_show`).
    @discardableResult
    public func buildForShow() -> Bool {
        guard fitHeight || fitWidth, viewCommitCount > 0, isStale else { return false }
        settleReveal()
        hiddenTimerFrame()
        return true
    }

    /// Runs `poll` while hidden using the runtime clock (`Runtime::poll_hidden`).
    @discardableResult
    public func pollHidden() -> Bool {
        let now = nowClock()
        drainNetworkChanges(at: now)
        if timerWake.isAsked && (pollWakeDeadline().map { $0 > now } ?? true) {
            cancelTimerFrame()
            return hasPendingHiddenWork
        }
        let stale = pollAlone(at: now)
        schedulePendingWakes(from: now)
        return stale
    }

    /// Executes `poll` alone without scheduling its new `wakeAfter` delays yet (`Runtime::poll_alone`).
    internal func pollAlone(at now: Double) -> Bool {
        _ = timerWake.step(.pollAlone)
        let clock = wallClock() ?? now
        currentTime = clock
        drainNetworkChanges(at: clock)
        schedulePendingWakes(from: clock)
        drainDueWakeDeadlines(through: clock)
        let before = latchSnapshot
        let poll = runPoll(at: clock, checkingFrameWork: true)
        let playgroundChanged = pollPlaygroundRestingWake(at: clock)
        let changed = poll.changed || playgroundChanged
        // The tree this change builds hasn't committed: input before the next frame commits it
        // apart (`self.pending.polled_change |= changed`).
        polledChange = polledChange || changed
        let stale = finishFrameLatch(before, changed: changed, frameWork: poll.frameWork,
                                     settings: poll.settings, at: clock)
        return stale || hasPendingHiddenWork
    }

    private var stepsFrames: Bool {
        pollWakeDeadline().map { $0 <= currentTime } ?? false
    }

    /// True when nothing other than a scheduled timer wake asks for a frame (`Runtime::rests`).
    public func rests() -> Bool {
        nextLoopWakeDeadline(after: currentTime) == nil && restsExceptLoop()
    }

    internal func restsExceptLoop() -> Bool {
        !isAnimating && restsButMotion
    }

    /// An app wake may poll without disturbing a running motion or loop. Any
    /// other work that already needs a frame takes the regular frame path.
    private var restsButMotion: Bool {
        !isStale && !hasPendingHiddenWork && !hasPendingActions
            && windowEffects.pendingOpacity == nil
            && !hasPendingAfterPresented && !hasAfterPresentedAnswers
            && !forceInitialSettle
            && pendingWindowFrame == nil
            && hoverDelays.isEmpty
            && !isTooltipWaiting
            && fieldSpelling.watch?.wakeAt == nil
            && kitHooks.pressRepeat.nextWakeDeadline(after: currentTime) == nil
            && !filesHeld
            && !hasPendingInput
            && !livePending
            && surfaces.isEmpty
            && !hasCappedReveal
            && !stepsFrames
    }

    /// Poll an app wake before acquiring a drawable. `nil` leaves an already
    /// pending frame alone. A requested frame consumes this poll exactly once.
    public func appWake(at now: Double) -> Bool? {
        guard restsButMotion, livePulseDeadline(at: now) != now else { return nil }
        let stale = pollAlone(at: now)
        let frame = stale || isStale || hasPendingInput || hasPendingActions
            || pendingWindowFrame != nil || windowEffects.pendingOpacity != nil
            || hasPendingAfterPresented || livePending || wantsFrameAfterPoll
        restingWakeFrame(frame)
        return frame
    }

    private var wantsFrameAfterPoll: Bool {
        keyboardInsetAnimating() || cxSettings.keyboard.blurPending
            || pendingUpdateWakes.contains { $0.delay == 0 }
            || (nextPendingKeyedWake() ?? .infinity) <= currentTime
            || (wallWakes.next(at: currentTime, pending: keyedWakeSchedule.pending, includingPending: false)
                ?? .infinity) <= currentTime
            || virtualFill.resuming(at: currentTime) || windowedItems.fill.resuming(at: currentTime)
    }

    /// Runs a due timer while resting (`Runtime::resting_wake`), returning whether the poll wants a frame,
    /// or `nil` when active work will drive the frame itself.
    public func restingWake() -> Bool? {
        restingWake(at: currentTime)
    }

    /// Evaluate rest at the last frame's clock, then run the timer at the
    /// new host timestamp. Advancing the frame clock before the check would
    /// classify every due timer as a request for continuous frames.
    func restingWake(at now: Double) -> Bool? {
        guard rests(), livePulseDeadline(at: now) != now else { return nil }
        let stale = pollAlone(at: now)
        return stale || hasPendingInput || pendingWindowFrame != nil || windowEffects.pendingOpacity != nil
            || wantsFrameAfterPoll
    }

    /// Records whether the host requested a frame after `restingWake()` (`Runtime::resting_wake_frame`).
    public func restingWakeFrame(_ frame: Bool) {
        if frame {
            timerWake.restingWakeFrame(true, at: currentTime)
        } else {
            schedulePendingWakes(from: currentTime)
        }
    }

    /// Cancels a pending timer-requested frame and schedules its wakes from the poll timestamp (`Runtime::cancel_timer_frame`).
    public func cancelTimerFrame() {
        guard let polled = timerWake.cancelTimerFrame() else { return }
        schedulePendingWakes(from: polled)
    }
}
