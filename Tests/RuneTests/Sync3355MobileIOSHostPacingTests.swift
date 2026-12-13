import Testing
@testable import Rune

// Port of upstream `crates/rune/src/platform/ios/pacing_tests.rs` (anomalyco/rune) against
// `Sources/Rune/IOS/IOSPacing.swift`: `Pacer` -> `IOSPacer`, `TargetPacer` -> `IOSTargetPacer`,
// `Instant` -> `IOSInstant`, `std::time::Duration` -> `Swift.Duration`,
// `Duration::from_secs_f64` -> `IOSPacing.duration(seconds:)`.

private typealias Effect = IOSPacerEffect
private typealias Event = IOSPacerEvent
private typealias State = IOSPacerState

private let watchdogTimeout = IOSPacing.watchdogTimeout
private let fallbackPeriod = IOSPacing.fallbackPeriod

private func collect(_ pacer: inout IOSPacer, _ event: Event) -> [Effect] {
    pacer.step(event)
}

/// `expect_timer`: a single `ScheduleTimer` effect, or `nil`.
private func timer(_ effects: [Effect]) -> (AttemptToken, Duration)? {
    guard effects.count == 1, case let .scheduleTimer(attempt, delay) = effects[0] else { return nil }
    return (attempt, delay)
}

/// After a missed native deadline the trip report precedes the first tick.
private func timerThenTick(_ effects: [Effect]) -> (AttemptToken, Duration)? {
    guard effects.count == 2 || effects.count == 3,
          case let .scheduleTimer(attempt, delay) = effects[0], effects.last == .deliverTick else { return nil }
    if effects.count == 3 {
        guard case .watchdogTripped(let report) = effects[1], report.reason == .initialStart,
              !report.hadNativeTick, report.tripCount == 1, report.elapsed >= report.timeout else { return nil }
    }
    return (attempt, delay)
}

private struct UnexpectedEffects: Error {}

// `#expect`/`#require` wrap their operands in closures, so `&pacer` cannot appear inside them;
// these helpers step the pacer first and then assert.
private func timerReq(_ effects: [Effect], sourceLocation: SourceLocation = #_sourceLocation) throws -> (AttemptToken, Duration) {
    guard let r = timer(effects) else {
        Issue.record("expected single ScheduleTimer effect, got \(effects)", sourceLocation: sourceLocation)
        throw UnexpectedEffects()
    }
    return r
}

private func timerThenTickReq(_ effects: [Effect], sourceLocation: SourceLocation = #_sourceLocation) throws -> (AttemptToken, Duration) {
    guard let r = timerThenTick(effects) else {
        Issue.record("expected [ScheduleTimer, DeliverTick], got \(effects)", sourceLocation: sourceLocation)
        throw UnexpectedEffects()
    }
    return r
}

private func expectEmpty(_ pacer: inout IOSPacer, _ event: Event, sourceLocation: SourceLocation = #_sourceLocation) {
    let effects = pacer.step(event)
    #expect(effects.isEmpty, "expected no effects for \(event), got \(effects)", sourceLocation: sourceLocation)
}

private func t(_ base: IOSInstant, _ dur: Duration) -> IOSInstant { base + dur }

/// `Duration::as_micros() as i64` (truncating).
private func micros(_ d: Duration) -> Int64 {
    let c = d.components
    return c.seconds * 1_000_000 + c.attoseconds / 1_000_000_000_000
}

private func secs(_ s: Double) -> Duration { IOSPacing.duration(seconds: s) }

private func isFallback(_ state: State) -> Bool {
    if case .fallback = state { return true }
    return false
}

@Suite struct Sync3355MobileIOSHostPacingTests {
    @Test func watchdogArmsOnResumeAndFallsBackToChained60hzAfterTimeout() throws {
        let t0 = IOSInstant.now()
        var p = IOSPacer()
        #expect(p.state == .paused)

        let fx = collect(&p, .resume(now: t0))
        let (a1, d1) = try timerReq(fx)
        #expect(d1 == watchdogTimeout)
        #expect(p.state == .watching(attempt: a1, due: t(t0, watchdogTimeout)))

        // Watchdog expires after 250 ms with zero CADisplayLink callbacks: enter 60 Hz fallback and
        // arm the next timer before delivering the tick.
        let t1 = t(t0, watchdogTimeout)
        let fx2 = collect(&p, .timerFired(attempt: a1, now: t1))
        #expect(fx2.count == 3)
        let (a2, d2) = try timerThenTickReq(fx2)
        #expect(a1 != a2)
        #expect(d2 == fallbackPeriod)
        #expect(p.state == .fallback(attempt: a2, due: t(t1, fallbackPeriod)))

        // Subsequent on-time ticks chain cleanly at 60 Hz.
        let t2 = t(t1, fallbackPeriod)
        let fx3 = collect(&p, .timerFired(attempt: a2, now: t2))
        #expect(fx3.count == 2)
        let (a3, d3) = try timerThenTickReq(fx3)
        #expect(a2 != a3)
        #expect(d3 == fallbackPeriod)
        #expect(p.state == .fallback(attempt: a3, due: t(t2, fallbackPeriod)))
    }

    @Test func nativeTickDuringWatchdogYieldsToCadisplaylinkAndIgnoresStaleWatchdog() throws {
        let t0 = IOSInstant.now()
        var p = IOSPacer()

        let (a1, _) = try timerReq(collect(&p, .resume(now: t0)))
        expectEmpty(&p, .nativeTick)
        #expect(p.state == .nativeRunning)

        // The already-scheduled watchdog timer firing later must do nothing.
        expectEmpty(&p, .timerFired(attempt: a1, now: t(t0, watchdogTimeout)))
        #expect(p.state == .nativeRunning)

        // Future pause/resume cycles stay on native CADisplayLink without arming watchdog timers.
        expectEmpty(&p, .pause)
        #expect(p.state == .nativePaused)
        expectEmpty(&p, .resume(now: t(t0, .seconds(1))))
        #expect(p.state == .nativeRunning)
    }

    @Test func nativeTickDuringFallbackYieldsImmediatelyBackToCadisplaylink() throws {
        let t0 = IOSInstant.now()
        var p = IOSPacer()

        let (a1, _) = try timerReq(collect(&p, .resume(now: t0)))
        let t1 = t(t0, watchdogTimeout)
        let (a2, _) = try timerThenTickReq(collect(&p, .timerFired(attempt: a1, now: t1)))
        #expect(isFallback(p.state))

        // A real CADisplayLink callback arrives while fallback is active: switch back to native.
        expectEmpty(&p, .nativeTick)
        #expect(p.state == .nativeRunning)

        // The in-flight fallback timer becomes a no-op.
        expectEmpty(&p, .timerFired(attempt: a2, now: t(t1, fallbackPeriod)))
        #expect(p.state == .nativeRunning)
    }

    @Test func shortPauseResumePreservesNext60hzDeadlineAndRejectsStaleTimer() throws {
        let t0 = IOSInstant.now()
        var p = IOSPacer()

        let (a1, _) = try timerReq(collect(&p, .resume(now: t0)))
        let t1 = t(t0, watchdogTimeout)
        let (a2, _) = try timerThenTickReq(collect(&p, .timerFired(attempt: a1, now: t1)))
        let expectedDue = t(t1, fallbackPeriod)

        // Pause shortly after the fallback tick: the next eligible 60 Hz deadline is preserved.
        expectEmpty(&p, .pause)
        #expect(p.state == .fallbackPaused(nextDue: expectedDue))

        // Resume before that deadline: re-arm for the remaining time only, with a fresh attempt.
        let resumeAt = t(t1, .milliseconds(8))
        let (a3, delay) = try timerReq(collect(&p, .resume(now: resumeAt)))
        #expect(a2 != a3)
        #expect(delay == expectedDue.saturatingDurationSince(resumeAt))
        #expect(p.state == .fallback(attempt: a3, due: expectedDue))

        // Stale timer from before the pause is ignored; only the fresh attempt fires.
        expectEmpty(&p, .timerFired(attempt: a2, now: expectedDue))
        let (a4, d4) = try timerThenTickReq(collect(&p, .timerFired(attempt: a3, now: expectedDue)))
        #expect(a3 != a4)
        #expect(d4 == fallbackPeriod)
    }

    @Test func longPauseResumeSchedulesImmediateTurnWithoutRewaitingWatchdog() throws {
        let t0 = IOSInstant.now()
        var p = IOSPacer()

        let (a1, _) = try timerReq(collect(&p, .resume(now: t0)))
        let t1 = t(t0, watchdogTimeout)
        let (a2, _) = try timerThenTickReq(collect(&p, .timerFired(attempt: a1, now: t1)))
        expectEmpty(&p, .pause)

        // Stale fallback timer fires while paused and is ignored (0% CPU at rest).
        expectEmpty(&p, .timerFired(attempt: a2, now: t(t1, fallbackPeriod)))

        // After a long idle, resuming schedules immediately (Duration.zero) rather than waiting
        // another 250 ms, then chains back to 60 Hz on delivery.
        let resumeAt = t(t1, .seconds(2))
        let (a3, delay) = try timerReq(collect(&p, .resume(now: resumeAt)))
        #expect(delay == .zero)
        let (a4, d4) = try timerThenTickReq(collect(&p, .timerFired(attempt: a3, now: resumeAt)))
        #expect(a3 != a4)
        #expect(d4 == fallbackPeriod)
    }

    @Test func pauseDuringWatchdogCancelsPendingTimerAndRearmsFreshWindow() throws {
        let t0 = IOSInstant.now()
        var p = IOSPacer()

        let (a1, _) = try timerReq(collect(&p, .resume(now: t0)))
        expectEmpty(&p, .pause)
        #expect(p.state == .paused)

        // Old watchdog timer firing after pause is ignored.
        expectEmpty(&p, .timerFired(attempt: a1, now: t(t0, watchdogTimeout)))

        // Resuming starts a fresh 250 ms watchdog window.
        let tResume = t(t0, .milliseconds(100))
        let (a2, delay) = try timerReq(collect(&p, .resume(now: tResume)))
        #expect(a1 != a2)
        #expect(delay == watchdogTimeout)
        #expect(p.state == .watching(attempt: a2, due: t(tResume, watchdogTimeout)))
    }

    @Test func panickingFrameKeepsNext60hzTickArmedLikeCadisplaylink() throws {
        let t0 = IOSInstant.now()
        var p = IOSPacer()

        let (a1, _) = try timerReq(collect(&p, .resume(now: t0)))
        let t1 = t(t0, watchdogTimeout)
        // ScheduleTimer precedes DeliverTick, so even if the frame fails during DeliverTick (and
        // never reports FrameDone / Pause), a2 is already queued and remains armed.
        let fx = collect(&p, .timerFired(attempt: a1, now: t1))
        let (a2, _) = try timerThenTickReq(fx)

        // Next 60 Hz tick arrives after the unwound frame and drives the following frame cleanly.
        let t2 = t(t1, fallbackPeriod)
        let (a3, delay) = try timerThenTickReq(collect(&p, .timerFired(attempt: a2, now: t2)))
        #expect(a2 != a3)
        #expect(delay == fallbackPeriod)
    }

    @Test func chainedDeadlinesAbsorbSmallJitterAvoidCatchupBurstsAndGuardEarlyWakes() throws {
        let t0 = IOSInstant.now()
        var p = IOSPacer()

        let (a1, _) = try timerReq(collect(&p, .resume(now: t0)))

        // Early wake during Watching re-arms for the remaining time without delivering a tick.
        let early = t(t0, .milliseconds(200))
        let (a2, rem) = try timerReq(collect(&p, .timerFired(attempt: a1, now: early)))
        #expect(rem == .milliseconds(50))
        // Stale a1 ignored.
        expectEmpty(&p, .timerFired(attempt: a1, now: t(t0, watchdogTimeout)))

        // Slightly late by 5 ms (< fallbackPeriod): next deadline stays phase-locked to due + period.
        let slightlyLate = t(t0, watchdogTimeout + .milliseconds(5))
        let (a3, d3) = try timerThenTickReq(collect(&p, .timerFired(attempt: a2, now: slightlyLate)))
        #expect(d3 == fallbackPeriod - .milliseconds(5))

        // Early wake during Fallback re-arms without delivering a tick early.
        let fallbackDue = t(t0, watchdogTimeout + fallbackPeriod)
        let earlyFb = fallbackDue - .milliseconds(2)
        let (a4, remFb) = try timerReq(collect(&p, .timerFired(attempt: a3, now: earlyFb)))
        #expect(remFb == .milliseconds(2))

        // Heavy main-thread stall (100 ms past due): advances from `now + fallbackPeriod` instead of
        // bursting catch-up frames at Duration.zero.
        let stalled = fallbackDue + .milliseconds(100)
        let (_, d5) = try timerThenTickReq(collect(&p, .timerFired(attempt: a4, now: stalled)))
        #expect(d5 == fallbackPeriod)
    }

    @Test func idempotentCallsPausedNativeTickAndTerminalInvalidation() throws {
        let t0 = IOSInstant.now()
        var p = IOSPacer()

        // Redundant Pause while already Paused is a no-op.
        expectEmpty(&p, .pause)

        // Redundant Resume while Watching keeps the original watchdog without rescheduling.
        let (a1, _) = try timerReq(collect(&p, .resume(now: t0)))
        expectEmpty(&p, .resume(now: t(t0, .milliseconds(100))))
        #expect(p.state == .watching(attempt: a1, due: t(t0, watchdogTimeout)))

        // Entering Fallback and calling Resume again is also a no-op.
        let t1 = t(t0, watchdogTimeout)
        let (a2, _) = try timerThenTickReq(collect(&p, .timerFired(attempt: a1, now: t1)))
        expectEmpty(&p, .resume(now: t1))

        // NativeTick arriving while FallbackPaused transitions to NativePaused without starting timers.
        expectEmpty(&p, .pause)
        expectEmpty(&p, .nativeTick)
        #expect(p.state == .nativePaused)

        // Invalidate is terminal and suppresses all subsequent events.
        expectEmpty(&p, .invalidate)
        #expect(p.state == .invalidated)
        expectEmpty(&p, .resume(now: t1))
        expectEmpty(&p, .pause)
        expectEmpty(&p, .nativeTick)
        expectEmpty(&p, .timerFired(attempt: a2, now: t1))
        expectEmpty(&p, .invalidate)
    }

    @Test func steady120hzPacingCancelsCallbackJitterAndPreservesExactCadence() {
        let base = IOSInstant.now()
        let mediaBase = 1_000.0
        let period = 1.0 / 120.0 // 8.333333 ms

        // Simulated main-thread callback jitter (early and late callbacks in seconds).
        let jitters = [0.0, 0.000_45, -0.000_30, 0.001_10, -0.000_20, 0.000_05]
        var pacer = IOSTargetPacer()
        var targets: [IOSInstant] = []

        for (frame, jitter) in jitters.enumerated() {
            let elapsed = Double(frame) * period + jitter
            let tickNow = base + secs(Swift.max(elapsed, 0))
            let mediaNow = mediaBase + Swift.max(elapsed, 0)
            let targetTs = mediaBase + (Double(frame) + 1.0) * period

            let paced = pacer.nextTarget(now: tickNow, mediaNow: mediaNow, targetTimestamp: targetTs)
            #expect(paced.fromDisplayLink)
            targets.append(paced.target)
        }

        for i in 1..<targets.count {
            let dtUs = micros(targets[i].saturatingDurationSince(targets[i - 1]))
            let expectedUs = Int64((period * 1_000_000.0).rounded())
            #expect(
                abs(dtUs - expectedUs) <= 2,
                "120 Hz target delta should stay locked at ~\(expectedUs) us despite callback jitter, got \(dtUs) us"
            )
        }
    }

    @Test func wrapAndJumpClampingKeepTargetsBoundedAndMonotonic() {
        let base = IOSInstant.now()
        var pacer = IOSTargetPacer()

        // Frame 1: normal 60 Hz frame.
        let f1 = pacer.nextTarget(now: base, mediaNow: 500.0, targetTimestamp: 500.0 + 1.0 / 60.0)
        #expect(f1.fromDisplayLink)
        #expect(f1.target == base + secs(1.0 / 60.0))

        // Frame 2: bogus huge forward jump (+30 s) must clamp to maxTargetLeadSecs ahead of now.
        let t2 = base + .milliseconds(16)
        let f2 = pacer.nextTarget(now: t2, mediaNow: 500.016, targetTimestamp: 530.016)
        #expect(f2.fromDisplayLink)
        #expect(f2.target == t2 + secs(IOSPacing.maxTargetLeadSecs))

        // Frame 3: clock wrap / backward targetTimestamp must never regress below f2.target.
        let t3 = base + .milliseconds(32)
        let f3 = pacer.nextTarget(now: t3, mediaNow: 500.032, targetTimestamp: 1.0)
        #expect(f3.fromDisplayLink)
        #expect(f3.target == f2.target, "backward wrap must clamp monotonically to previous target")

        // Frame 4: non-finite / zero targetTimestamp falls back to now, still clamped monotonically.
        let t4 = base + .milliseconds(48)
        let f4Nan = pacer.nextTarget(now: t4, mediaNow: 500.048, targetTimestamp: .nan)
        #expect(!f4Nan.fromDisplayLink)
        #expect(f4Nan.target == f2.target)

        let f4Inf = pacer.nextTarget(now: t4, mediaNow: 500.048, targetTimestamp: .infinity)
        #expect(!f4Inf.fromDisplayLink)
        #expect(f4Inf.target == f2.target)

        let f4Zero = pacer.nextTarget(now: t4, mediaNow: 500.048, targetTimestamp: 0.0)
        #expect(!f4Zero.fromDisplayLink)
        #expect(f4Zero.target == f2.target)

        // Frame 5: once wall time catches up past the clamped future target, pacing resumes cleanly.
        let t5 = base + .milliseconds(200)
        let f5 = pacer.nextTarget(now: t5, mediaNow: 500.200, targetTimestamp: 500.208)
        #expect(f5.fromDisplayLink)
        #expect(f5.target == t5 + .milliseconds(8))
        #expect(f5.target > f2.target)
    }

    @Test func targetPacerPauseResumeAndFallbackTimerTicksStayMonotonic() {
        let base = IOSInstant.now()
        var pacer = IOSTargetPacer()
        #expect(pacer.phase == .idle)
        #expect(pacer.lastTarget == nil)

        // Pausing before any frame stays Idle.
        pacer.pause()
        #expect(pacer.phase == .idle)

        // First paced frame targets base + 16.67 ms.
        let f1 = pacer.nextTarget(now: base, mediaNow: 10.0, targetTimestamp: 10.0 + 1.0 / 60.0)
        if case .active(_, let lastMedia) = pacer.phase {
            #expect(lastMedia != nil)
        } else {
            Issue.record("expected .active(lastMedia: some), got \(pacer.phase)")
        }

        // Pause transitions to Paused while retaining lastTarget.
        pacer.pause()
        #expect(pacer.phase == .paused(lastTarget: f1.target))

        // Quick resume 4 ms later with a fallback timer tick (targetTimestamp = nil) must not step
        // backwards earlier than f1.target.
        let tQuick = base + .milliseconds(4)
        let f2 = pacer.nextTarget(now: tQuick, mediaNow: 10.004, targetTimestamp: nil)
        #expect(!f2.fromDisplayLink)
        #expect(f2.target == f1.target)
        #expect(pacer.phase == .active(lastTarget: f1.target, lastMedia: nil))

        // Next fallback tick 20 ms after base advances cleanly to now.
        let tFb = base + .milliseconds(20)
        let f3 = pacer.nextTarget(now: tFb, mediaNow: 10.020, targetTimestamp: nil)
        #expect(!f3.fromDisplayLink)
        #expect(f3.target == tFb)

        // Long pause (e.g. backgrounded for 10 seconds) then resume on CADisplayLink jumps cleanly
        // to the new display target.
        pacer.pause()
        let tLong = base + .seconds(10)
        let f4 = pacer.nextTarget(now: tLong, mediaNow: 20.0, targetTimestamp: 20.008)
        #expect(f4.fromDisplayLink)
        #expect(f4.target == tLong + .milliseconds(8))
        #expect(pacer.lastTarget == f4.target)
    }

    @Test func resolveDisplayLinkTargetPrefersTargetTimestampThenTimestampPlusDuration() {
        let resolve = IOSPacing.resolveDisplayLinkTarget(targetTimestamp:timestamp:duration:)

        // Prefers targetTimestamp even when timestamp + duration differs (ProMotion).
        #expect(resolve(100.008, 100.000, 0.016) == 100.008)

        // Falls back to timestamp + duration when targetTimestamp is zero/invalid.
        #expect(resolve(0.0, 100.000, 0.016) == 100.016)
        #expect(resolve(.nan, 100.000, 0.016) == 100.016)

        // Returns nil when simulator reports all zeros or non-finite values.
        #expect(resolve(0.0, 0.0, 0.0) == nil)
        #expect(resolve(0.0, 100.0, 0.0) == nil)
        #expect(resolve(0.0, 0.0, 0.016) == nil)
        #expect(resolve(-1.0, -2.0, 0.016) == nil)
        #expect(resolve(.infinity, .infinity, 0.016) == nil)
    }

    @Test func touchInstantAndTouchToFrameLatencyMatchMediaClockDelta() {
        func touchInstant(_ now: IOSInstant, _ mediaNow: Double, _ touch: Double) -> IOSInstant {
            IOSPacing.touchInstant(now: now, mediaNow: mediaNow, touchMediaSecs: touch)
        }
        // Anchor at a safe offset from process start.
        let anchor = IOSInstant.now() + .seconds(10)

        // Hardware touch occurred at media 200.000, delivered on main thread 3 ms later at 200.003.
        let touchAt = touchInstant(anchor, 200.003, 200.000)
        #expect(touchAt == anchor - .milliseconds(3))

        // Display link fires 2 ms after touch delivery (media 200.005) targeting 200.013333 (120 Hz).
        var pacer = IOSTargetPacer()
        let tickNow = anchor + .milliseconds(2)
        let paced = pacer.nextTarget(now: tickNow, mediaNow: 200.005, targetTimestamp: 200.013_333)

        // End-to-end touch-to-frame latency equals 200.013333 - 200.000 = 13.333 ms.
        let latency = IOSPacing.touchToFrameLatency(touchAt: touchAt, frameTarget: paced.target)
        #expect(
            abs(micros(latency) - 13_333) <= 2,
            "expected ~13333 us touch-to-frame latency, got \(micros(latency)) us"
        )

        // Synthesized zero, negative, non-finite, or future touch timestamps fall back to now.
        #expect(touchInstant(anchor, 200.0, 0.0) == anchor)
        #expect(touchInstant(anchor, 200.0, -5.0) == anchor)
        #expect(touchInstant(anchor, 200.0, .nan) == anchor)
        #expect(touchInstant(anchor, 200.0, 200.5) == anchor)
        #expect(touchInstant(anchor, .nan, 199.0) == anchor)

        // Extremely stale touch timestamps clamp to maxTouchAgeSecs.
        #expect(touchInstant(anchor, 200.0, 100.0) == anchor - secs(IOSPacing.maxTouchAgeSecs))

        // Touch-to-frame latency saturates at zero if target is not after touchAt.
        #expect(IOSPacing.touchToFrameLatency(touchAt: anchor + .milliseconds(5), frameTarget: anchor) == .zero)
    }
}
