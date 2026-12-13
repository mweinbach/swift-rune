import RuneMotion
import Testing
@testable import Rune

@Suite("Window timers and missed frames")
struct DesktopTimerStallTests {
    @MainActor @Test
    func aWithheldTimerFrameRunsCoveredExactlyOnceAtTheBound() throws {
        let runtime = Runtime(state: 0, viewport: Vec2(20, 20), pixelScale: 1) { _, _ in el().size(20, 20) }
        runtime.poll = { polls, _, transaction in
            polls += 1
            transaction.wakeAfter(0.1)
            return true
        }
        runtime.setLiveVisible(true)
        _ = runtime.frame(at: 0)
        runtime.update { _, _ in }
        try #require(runtime.isStale && !runtime.rests())
        let due = try #require(runtime.wakeDeadline())
        let now = due + 0.001
        let polls = runtime.state
        let before = runtime.commitCount
        var frame = WindowTimerFrame()
        frame.askedQuiet(now: now)
        let bound = now + WindowPacingConstants.timerFrameStall
        #expect(frame.wait(due: due, now: now) == bound)
        #expect(!frame.stalled(now: bound.nextDown))
        #expect(frame.stalled(now: bound))
        coveredStep(runtime, at: bound)
        #expect(runtime.state == polls + 1 && runtime.commitCount == before)
        let next = try #require(runtime.wakeDeadline())
        #expect(next > bound)
        frame.drawn()
        frame.askedQuiet(now: bound)
        #expect(frame.wait(due: next, now: bound) == next)
        frame.drawn()
        #expect(!frame.stalled(now: bound + 1))
    }

    @Test func aMissingDrawableNeverSchedulesABusyPoll() {
        let pace = WindowPacingConstants.self
        let now = 20.0
        for reason in [WindowMissed.occluded, .timeout, .outdated, .unconfigured] {
            for paced in [false, true] {
                for wait in [0, pace.occludedRetry, 60] {
                    var backoff = WindowBackoff.seeded(occluded: wait, hidden: pace.timeoutRetry)
                    _ = backoff.step(.missed(reason, paced: paced, now: now))
                    if let deadline = backoff.deadline {
                        #expect(deadline > now && deadline <= now + pace.occludedMax)
                    } else {
                        #expect(paced && reason == .timeout)
                    }
                }
            }
        }
        var backoff = WindowBackoff()
        for (missed, multiplier) in [(WindowMissed.occluded, 1.0), (.occluded, 2),
                                     (.outdated, 1), (.occluded, 4)] {
            _ = backoff.step(.missed(missed, paced: true, now: now))
            #expect(backoff.deadline == now + pace.occludedRetry * multiplier)
        }
    }
}
