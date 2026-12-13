import Testing
@testable import Rune

@Suite("Hidden frame and quiet timer pacing")
struct HiddenPaceTests {
    @Test func firstChangeRendersNowAndLaterChangesShareOneRefresh() {
        var pace = HiddenPace()
        let first = pace.changed(0)
        #expect(first)
        pace.rendered(0)
        #expect(pace.deadline == nil)
        let early = pace.changed(0.1)
        let later = pace.changed(0.2)
        #expect(!early && !later)
        #expect(pace.deadline == 0.25)
        let before = pace.takeDue(0.249)
        let due = pace.takeDue(0.25)
        let duplicate = pace.takeDue(0.25)
        #expect(!before && due && !duplicate)
        #expect(pace.deadline == nil)
        let ready = pace.changed(0.25)
        #expect(ready)
        pace.rendered(0.25)
        #expect(pace.deadline == nil)
        let afterQuiet = pace.changed(5)
        #expect(afterQuiet)
        pace.rendered(5)
        pace.changed(5.1)
        #expect(pace.deadline == 5.25)
        pace.reset()
        #expect(pace == .fresh)
        let onceShown = pace.changed(5.1)
        #expect(onceShown)
    }

    @Test func liveChangeAtADeadlineConsumesThePriorWakeEvenBeforeSubmission() {
        var pace = HiddenPace()
        pace.rendered(8)
        pace.changed(8.01)
        #expect(!pace.ready(8.2))
        let render = pace.changed(8.25)
        #expect(render)
        #expect(pace.deadline == nil)
        let skipped = pace.takeDue(9)
        #expect(!skipped)
    }

    @Test func floatDisplayPeriodPaysOnlyTheDisplayLinkSlack() {
        let period = Double(Float(1) / 60)
        #expect(WindowPacingConstants.timerWantsFrame(wakeDue: period, nextFrame: period - 0.0001))
        #expect(!WindowPacingConstants.timerWantsFrame(wakeDue: period, nextFrame: period - 0.050))
        #expect(!WindowPacingConstants.timerWantsFrame(wakeDue: nil, nextFrame: period))
        #expect(!WindowPacingConstants.timerWantsFrame(wakeDue: period, nextFrame: nil))
    }

    @Test func everyTimerSequencePreservesQuietLatchAndTimerDebt() {
        var visited = 0
        func visit(_ state: WindowTimerFrame, quiet: Bool, owed: Double?, depth: Int) {
            visited += 1
            guard state.isQuiet == quiet && state.owed == owed else {
                Issue.record("Timer latch diverged at \(state), expected quiet \(quiet) owed \(String(describing: owed))")
                return
            }
            for later in 0..<8 {
                let now = Double(later) * 0.1 + Double(later & 1) * WindowPacingConstants.timerFrameStall
                let stalled = owed.map { now >= $0 + WindowPacingConstants.timerFrameStall } ?? false
                guard state.stalled(now: now) == stalled else {
                    Issue.record("Stall mismatch at \(now) for \(state)")
                    return
                }
                for due in [nil, 0, now, now + 9] {
                    let expected = if let due, let owed, due <= now {
                        Optional(owed + WindowPacingConstants.timerFrameStall)
                    } else { due }
                    guard state.wait(due: due, now: now) == expected else {
                        Issue.record("Wait mismatch at \(now) for \(state)")
                        return
                    }
                }
            }
            guard depth < 6 else { return }
            let now = Double(depth + 1) * 0.1
            var next = state
            next.askedQuiet(now: now)
            visit(next, quiet: true, owed: owed ?? now, depth: depth + 1)
            next = state
            next.stalledAgain(now: now)
            visit(next, quiet: quiet, owed: now, depth: depth + 1)
            next = state
            next.drawn()
            visit(next, quiet: quiet, owed: nil, depth: depth + 1)
            next = state
            next.noLongerQuiet()
            visit(next, quiet: false, owed: owed, depth: depth + 1)
            next = state
            if next.takeQuiet() != quiet { Issue.record("Take-quiet mismatch for \(state)") }
            visit(next, quiet: false, owed: owed, depth: depth + 1)
        }
        visit(.init(), quiet: false, owed: nil, depth: 0)
        #expect(visited == 19_531)
    }
}
