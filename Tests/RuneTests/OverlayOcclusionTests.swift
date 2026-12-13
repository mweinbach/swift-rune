import Testing
@testable import Rune

@Suite struct OverlayOcclusionTests {
    @Test func coveringPausesPresentationUntilAnActualVisibilityChange() {
        let spec = OverlaySpec(name: "cover", size: Vec2(120, 40), makeState: { [Bool]() }) { _, _ in
            el().sizeFull().bg(.srgb(1, 0, 0))
        }
        let panel = OverlayHandle(configured: ConfiguredOverlay(spec: spec), inCanvas: true)
        panel.runtime.onVisibility = { state, shown, _ in state.append(shown) }
        panel.show()
        #expect(panel.present(at: 0) != nil)
        #expect(panel.runtime.liveVisible)
        #expect(panel.setOccluded(true))
        #expect(panel.isVisible && panel.isFrameless && !panel.runtime.liveVisible)
        #expect(panel.present(at: 0.1) == nil)
        #expect(panel.setOccluded(true))
        panel.show()
        #expect(!panel.runtime.liveVisible)
        #expect(panel.setOccluded(false))
        #expect(panel.runtime.liveVisible && panel.isDirty)
        #expect(panel.present(at: 0.2) != nil)
        panel.hide()
        #expect(panel.setOccluded(false))
        #expect(!panel.runtime.liveVisible && panel.isFrameless)
        #expect(panel.readState { $0 } == [false, true, false])
        panel.close()
        #expect(!panel.setOccluded(true))
    }

    @Test func turnsPrioritizeMissCoverageHoldAndCompositorReadiness() {
        for raw in 0..<256 {
            func flag(_ bit: Int) -> Bool { raw & (1 << bit) != 0 }
            let gate = OverlayTurnGate(prewarm: flag(0), occluded: flag(1), dirty: flag(2), idle: flag(3),
                                       retry: flag(4) ? 1 : nil, missedThisTurn: flag(5),
                                       awaitingFrame: flag(6), held: flag(7))
            var reads = 0
            let actual = OverlayTurn.decide(gate) { reads += 1; return 0.5 }
            let expected: OverlayTurn
            if flag(5) && !flag(0) { expected = .backedOff }
            else if flag(1) && !flag(0) { expected = .occluded(recheck: !flag(4)) }
            else if !flag(0) && flag(7) { expected = .rest }
            else if !flag(2) && flag(3) { expected = .rest }
            else if !flag(0) && flag(6) { expected = .awaitingFrame }
            else if !flag(0) && flag(4) { expected = .backedOff }
            else { expected = .draw }
            #expect(actual == expected)
            #expect(reads <= 1)
            if flag(0) || flag(5) || !flag(4) { #expect(reads == 0) }
        }
        #expect(!OverlayTurn.isAwaitingFrame(frameReady: false, deviceLost: true))
        #expect(OverlayTurn.isAwaitingFrame(frameReady: false, deviceLost: false))
        #expect(!OverlayTurn.wantsMore(idle: false, awaitingFrame: true))
        #expect(OverlayTurn.isFrameless(drawing: true, occluded: false, awaitingFrame: true))
        #expect(OverlayTurn.pollsOnlyWhenDrawing(shown: true, occluded: true, awaitingFrame: false))
    }

    @Test func coveredDelayDoublesToTwoSecondsAndResetsOnReveal() {
        var p = OverlayFramePacer()
        for _ in 0..<3 {
            p.orderedIn()
            var now = 10.0
            for seconds in [0.25, 0.5, 1, 2, 2] {
                p.beginTurn()
                #expect(p.decide(covered: true, at: now) == .occluded(recheck: true))
                p.missed(.occluded, at: now)
                #expect(p.retry.deadline == now + seconds)
                #expect(p.decide(covered: true, at: now) == .backedOff)
                p.beginTurn()
                now += seconds
                #expect(p.decide(covered: true, at: now - 0.001) == .occluded(recheck: false))
            }
            p.uncovered(prior: .shown(occluded: true), now: now)
            #expect(p.retry.deadline == nil)
            #expect(p.decide(covered: false, at: now) == .draw)
            p.hidden()
        }
    }

    @Test func shownRevealReleasesOnlyTheOcclusionDeadline() {
        var p = OverlayFramePacer()
        for miss: WindowMissed in [.outdated, .unconfigured, .timeout] {
            p.missed(miss, at: 1)
            let deadline = p.retry.deadline
            p.uncovered(prior: .shown(occluded: true), now: 1.003)
            #expect(deadline != nil && p.retry.deadline == deadline)
            p.beginTurn()
            p.uncovered(prior: .shown(occluded: false), now: 1.004)
            #expect(p.retry.deadline == deadline)
        }
        p.missed(.occluded, at: 3)
        p.beginTurn()
        p.uncovered(prior: .shown(occluded: true), now: 3.003)
        #expect(p.retry.deadline == nil)
        #expect(p.decide(covered: false, at: 3.003) == .draw)
        p.missed(.occluded, at: 4)
        p.beginTurn()
        p.uncovered(prior: .hidden(releaseAt: nil), now: 4.003)
        #expect(p.retry.deadline == 4.25)
        p.uncovered(prior: .fadingOut(until: 5, length: 1, occluded: true), now: 4.003)
        #expect(p.retry.deadline == 4.25)
        #expect(p.retry.occluded == 0.25)
    }

    @Test func sameTurnRevealArmsImmediateWakeButKeepsTheMissGuard() {
        var p = OverlayFramePacer()
        p.missed(.occluded, at: 1)
        p.steppedWake()
        #expect(p.turn.stepped && p.turn.missedThisTurn)
        p.uncovered(prior: .shown(occluded: true), now: 1.003)
        p.uncovered(prior: .shown(occluded: false), now: 1.004)
        #expect(p.retry.deadline == 1.003)
        #expect(p.decide(covered: false, at: 1.003) == .backedOff)
        p.beginTurn()
        #expect(p.decide(covered: false, at: 1.003) == .draw)
        p.missed(.occluded, at: 5)
        p.uncovered(prior: .shown(occluded: true), now: 12)
        #expect(p.retry.deadline == 5.25)
    }

    @Test func panelReadsOncePerOpportunityAndOrderingGetsTwoPrimedFrames() {
        var p = OverlayFramePacer()
        var reads = 0
        func covered() -> Bool { reads += 1; return true }
        p.orderedIn()
        let first = p.sample(covered)
        let again = p.sample(covered)
        #expect(!first && !again && reads == 1)
        p.claimed()
        p.submitted()
        p.beginTurn()
        let second = p.sample(covered)
        #expect(!second && reads == 2)
        p.claimed()
        p.submitted()
        p.beginTurn()
        let after = p.sample(covered)
        #expect(after && reads == 3)
        p.orderedIn()
        _ = p.sample { false }
        #expect(!p.prime.presumes)
        let notification = p.sample(notification: true, covered)
        #expect(notification && reads == 4)
        p.orderedIn()
        p.hidden()
        #expect(!p.prime.presumes)
    }
}
