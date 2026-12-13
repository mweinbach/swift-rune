import Testing
@testable import Rune

@Suite("Hover enter deferral")
struct DeferredHoverEnterTests {
    @Test func waitCanBeRearmedUntilThePointerLeaves() {
        var state: DelayedHoverPhase? = .shown
        #expect(stepHoverDelayState(&state, event: .deferEnter(delay: 0.25, now: 1)) == [.wakeAt(1.25)])
        #expect(state == .enterDue(due: 1.25))
        #expect(stepHoverDelayState(&state, event: .due(now: 1.24)).isEmpty)
        #expect(stepHoverDelayState(&state, event: .due(now: 1.25)) == [.report(true)])
        #expect(stepHoverDelayState(&state, event: .deferEnter(delay: 0.25, now: 2)) == [.wakeAt(2.25)])
        let out = HoverDelayEvent.settle(inside: false, mayEnter: true, enterDelay: 0.1, leaveDelay: 0.25, now: 2.1)
        #expect(stepHoverDelayState(&state, event: out).isEmpty)
        #expect(state == nil)
        #expect(stepHoverDelayState(&state, event: .due(now: 3)).isEmpty)
    }

    @MainActor
    @Test func callbackCanDelayAnotherEnterAndLeavingCancelsWithoutAnUnmatchedExit() {
        for leave in [false, true] {
            final class Events { var history: [Bool] = [] }
            let reports = Events()
            let rt = Runtime(state: (), viewport: Vec2(220, 80)) { _, _ in
                row().sizeFull().child(
                    el().key("hover").size(100, 70).hoverDelays(enter: 0.1, leave: 0)
                        .onHoverChange { _, inside, tx in
                            reports.history.append(inside)
                            if reports.history.count == 1 { tx.deferHoverEnter(0.2) }
                            tx.liveOnly()
                        }
                )
            }
            _ = rt.frame(at: 0)
            rt.pointerMove(to: Vec2(10, 20), at: 0.01)
            _ = rt.frame(at: 0.11)
            #expect(reports.history == [true])
            #expect(abs((rt.hoverDelays.nextDue() ?? 0) - 0.31) < 0.0001)
            if leave { rt.pointerMove(to: Vec2(190, 20), at: 0.2) }
            _ = rt.frame(at: 0.30)
            #expect(reports.history == [true])
            _ = rt.frame(at: 0.31)
            #expect(reports.history == (leave ? [true] : [true, true]))
            rt.pointerLeave(at: 0.4)
            _ = rt.frame(at: 0.4)
            #expect(reports.history == (leave ? [true] : [true, true, false]))
        }
    }

    @MainActor
    @Test func immediateObserverCannotAccidentallyRearm() {
        let rt = Runtime(state: [Bool](), viewport: Vec2(100, 80)) { _, _ in
            el().key("hover").sizeFull().onHoverChange { state, inside, tx in
                state.append(inside)
                tx.deferHoverEnter(0.1)
            }
        }
        _ = rt.frame(at: 0)
        rt.pointerMove(to: Vec2(10, 10), at: 0.1)
        _ = rt.frame(at: 0.2)
        _ = rt.frame(at: 0.3)
        rt.pointerLeave(at: 0.4)
        _ = rt.frame(at: 0.5)
        #expect(rt.state == [true, false])
        #expect(rt.hoverDelays.nextDue() == nil)
    }
}
