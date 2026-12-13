// crates/rune-present/src/pacing/ios_tests.rs and platform/ios/pacing_tests.rs
import Testing
@testable import Rune

@Suite("Display-link native cadence and fallback", .serialized)
@MainActor struct IOSPacingWatchdogTests {
    private final class Clock {
        var time = IOSInstant(seconds: 10)
    }

    @Test func pauseInsideFallbackTickInvalidatesItsAlreadyArmedSuccessor() {
        let clock = Clock()
        let host = IOSDisplayLinkWatchdog { clock.time }
        var ticks = 0
        var scheduled: AttemptToken?
        host.onFallbackTick = { [weak host] in
            guard let host else { return }
            ticks += 1
            if case let .fallback(attempt, _) = host.pacer.state { scheduled = attempt }
            host.pause()
        }
        host.resume()
        guard case let .watching(first, due) = host.pacer.state else {
            Issue.record("First resume must arm the display link watchdog")
            return
        }
        #expect(due == clock.time + IOSPacing.watchdogTimeout)
        clock.time = due
        host.timerFired(first)
        guard let scheduled else {
            Issue.record("The next fallback timer is armed before delivering a tick")
            return
        }
        let deadline = due + IOSPacing.fallbackPeriod
        #expect(host.pacer.state == .fallbackPaused(nextDue: deadline))
        clock.time = deadline
        host.timerFired(scheduled)
        #expect(ticks == 1 && host.pacer.state == .fallbackPaused(nextDue: deadline))

        clock.time = due + .seconds(30)
        host.resume()
        guard case let .fallback(resumed, next) = host.pacer.state else {
            Issue.record("A long pause must resume fallback immediately")
            return
        }
        #expect(next == clock.time)
        host.pause()
        host.timerFired(resumed)
        #expect(ticks == 1 && host.pacer.state == .fallbackPaused(nextDue: clock.time))
        host.invalidate()
        #expect(host.pacer.state == .invalidated && host.onFallbackTick == nil)
    }

    @Test func firstNativeFrameSelectsZeroTimerPacingAcrossPauseAndResume() {
        let clock = Clock()
        let host = IOSDisplayLinkWatchdog { clock.time }
        host.onFallbackTick = { Issue.record("A native display must suppress fallback frames") }
        host.resume()
        guard case let .watching(watchdog, due) = host.pacer.state else {
            Issue.record("Missing initial watchdog")
            return
        }
        #expect(due == clock.time + IOSPacing.watchdogTimeout)
        let period = 1.0 / 120.0
        clock.time = clock.time + IOSPacing.duration(seconds: period)
        host.nativeTick()
        #expect(host.pacer.state == .nativeRunning)
        var target = IOSTargetPacer()
        let frame = target.nextTarget(now: clock.time, mediaNow: 10, targetTimestamp: 10 + period)
        #expect(frame.fromDisplayLink)
        clock.time = due
        host.timerFired(watchdog)
        #expect(host.pacer.state == .nativeRunning)
        for _ in 1...3 {
            host.pause()
            #expect(host.pacer.state == .nativePaused)
            clock.time = clock.time + .seconds(1)
            host.resume()
            #expect(host.pacer.state == .nativeRunning)
        }
        host.invalidate()
    }
}


extension IOSPacingWatchdogTests {
    @Test func foregroundWhilePausedSurvivesLateNativeTicksAndAnotherPause() throws {
        let clock = Clock()
        let host = IOSDisplayLinkWatchdog { clock.time }
        defer { host.invalidate() }
        host.resume()
        host.nativeTick()
        host.pause()
        #expect(host.pacer.state == .nativePaused)
        host.foreground()
        host.foreground()
        host.nativeTick()
        #expect(host.pacer.state == .pausedPostForeground)
        host.resume()
        guard case .watching(let old, _) = host.pacer.state else {
            Issue.record("Foreground followed by resume must await the next native tick")
            return
        }
        host.pause()
        clock.time = clock.time + .seconds(3)
        host.resume()
        guard case let .watching(new, due) = host.pacer.state else {
            Issue.record("A pause during the post-foreground watch must rearm on resume")
            return
        }
        #expect(old != new)
        #expect(host.pacer.watchdogReason == .postForeground)
        #expect(due == clock.time + IOSPacing.watchdogTimeout)
        clock.time = due
        host.timerFired(old)
        #expect(!host.isFallbackPacing)
        host.timerFired(new)
        #expect(host.isFallbackPacing && host.pacer.tripCount == 1)
        host.nativeTick()
        #expect(host.pacer.state == .nativeRunning)
        host.pause()
        host.resume()
        #expect(host.pacer.state == .nativeRunning)
    }

    @Test func repeatedTripsIdentifyInitialStartupAndForegroundStalls() throws {
        let now = IOSInstant(seconds: 30)
        var pacer = IOSPacer()
        #expect(pacer.stepPure(.foreground(now: now)).isEmpty)
        _ = pacer.stepPure(.resume(now: now))
        guard case let .watching(start, due) = pacer.state else {
            Issue.record("Missing initial watch")
            return
        }
        let initial = pacer.stepPure(.timerFired(attempt: start, now: due))
        try #require(initial.count == 3)
        guard case .scheduleTimer(let old, _) = initial[0],
              case .watchdogTripped(let first) = initial[1], initial.last == .deliverTick else {
            Issue.record("Schedule and report must precede tick delivery")
            return
        }
        #expect(first.reason == .initialStart && !first.hadNativeTick && first.tripCount == 1)
        #expect(first.elapsed == IOSPacing.watchdogTimeout && first.timeout == first.elapsed)
        let foreground = due + .seconds(1)
        _ = pacer.stepPure(.foreground(now: foreground))
        guard case let .watching(post, deadline) = pacer.state else {
            Issue.record("Foreground must rearm while fallback is pacing")
            return
        }
        #expect(pacer.stepPure(.timerFired(attempt: old, now: deadline)).isEmpty)
        #expect(pacer.stepPure(.foreground(now: deadline)).isEmpty)
        let early = pacer.stepPure(.timerFired(attempt: post, now: foreground + .milliseconds(13)))
        guard case .scheduleTimer(let retry, let delay)? = early.first else {
            Issue.record("Early timer must rearm for the remaining interval")
            return
        }
        #expect(delay == IOSPacing.watchdogTimeout - .milliseconds(13))
        let next = pacer.stepPure(.timerFired(attempt: retry, now: deadline + .milliseconds(4)))
        try #require(next.count == 3)
        guard case .watchdogTripped(let second) = next[1] else {
            Issue.record("Missing post-foreground report")
            return
        }
        #expect(second.attempt == retry && second.reason == .postForeground)
        #expect(second.elapsed == IOSPacing.watchdogTimeout + .milliseconds(4))
        #expect(!second.hadNativeTick && second.tripCount == 2)
        _ = pacer.stepPure(.nativeTick)
        _ = pacer.stepPure(.foreground(now: deadline))
        guard case let .watching(third, thirdDue) = pacer.state else {
            Issue.record("A new foreground must rearm native pacing")
            return
        }
        let reported = pacer.stepPure(.timerFired(attempt: third, now: thirdDue))
        try #require(reported.count == 3)
        guard case .watchdogTripped(let report) = reported[1] else {
            Issue.record("Missing native-recovery report")
            return
        }
        #expect(report.hadNativeTick && report.tripCount == 3)
        #expect(report.diagnosticMessage().contains("post_foreground"))
        #expect(report.diagnosticMessage().contains("had_native_tick=true"))
        _ = pacer.stepPure(.invalidate)
        #expect(pacer.stepPure(.foreground(now: now)).isEmpty)
        #expect(pacer.state == .invalidated)
    }
}
