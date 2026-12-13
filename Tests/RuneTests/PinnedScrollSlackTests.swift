import RuneMotion
import Testing
@testable import Rune

@Suite("Pinned stack slack timing")
struct PinnedScrollSlackTests {
    private struct Dock {
        var rows = 30
        var height: Float = 120
        var hidden = false
    }

    private func make(native: Bool = false, readsScroll: Bool = false) -> Runtime<Dock> {
        let runtime = Runtime(state: Dock(), viewport: Vec2(320, 400)) { state, cx in
            if readsScroll { _ = cx.scrollOffset(of: "scroll") }
            var spec = GrowthSpec(spring: Spring(duration: 0.08, bounce: 0))
            spec.edge.maskMax = 0
            spec.edge.floor = 0
            let stack: El<Dock> = col().key("stack").wFull().growth(spec)
                .virtualRows(state.rows, 48, key: { _, i in "r\(i)" }) { _, i in
                    el().wFull().h(i >= 30 ? 12 : 48)
                }
            return col().size(320, 400).child(
                col().key("scroll").wFull().grow(1).shrink().hidden(state.hidden)
                    .scrollY(stickBottom: true).child(stack)
            ).child(el().key("dock").wFull().h(state.height))
        }
        tick(runtime, native: native, at: 0)
        for _ in 0..<8 {
            tick(runtime, native: native)
            if !runtime.isAnimating { break }
        }
        return runtime
    }

    private func tick(_ runtime: Runtime<Dock>, native: Bool = false, at: Double? = nil) {
        let next = at ?? runtime.currentTime + 1.0 / 120
        if native { _ = runtime.renderFrame(at: next) }
        else { _ = runtime.frame(at: next) }
    }

    private func open(_ runtime: Runtime<Dock>, native: Bool = false) throws -> String {
        runtime.update { state, tx in
            state.height = 36
            state.rows += 1
            tx.motionCurve(.tween(duration: 0.025, easing: .easeOut))
        }
        let path = try #require(runtime.flatNodes.first { $0.key == "scroll" }?.path)
        for _ in 0..<48 {
            tick(runtime, native: native)
            if !runtime.isAnimating { break }
        }
        let slack = try #require(runtime.slice2State.scrollSlacks[path])
        #expect(slack.height > 20)
        #expect(slack.holdWakeAt != nil)
        #expect(!slack.moving)
        #expect(!runtime.isAnimating)
        return path
    }

    @Test(arguments: [false, true])
    func mountedRevealsSurviveAnIdleHoldInTheirViewportOrItsDescendant(nested: Bool) throws {
        let rt = Runtime(state: (), viewport: Vec2(320, 300)) { _, _ in
            col().key("outer").sizeFull().scrollY()
                .child(el().key("target").size(80, 32))
                .child(col().key("inner").size(320, 180).scrollY()
                    .child(el().key("nested-target").size(80, 32)))
                .child(col().key("sibling").size(320, 40).scrollY()
                    .child(el().key("other").size(80, 32)))
        }
        _ = rt.frame(at: 0)
        let outer = try #require(rt.flatNodes.first { $0.key == "outer" }?.path)
        let inner = try #require(rt.flatNodes.first { $0.key == "inner" }?.path)
        let sibling = try #require(rt.flatNodes.first { $0.key == "sibling" }?.path)
        let hold = nested ? inner : outer
        rt.slice2State.scrollSlacks[hold] = ScrollSlack(track: GrowTrack(h: 12), phase: .held(grewAt: 0))
        rt.scrollRequestsState.reveals = [
            .init(scope: nil, key: "target", viewport: outer, center: false, atEnd: false),
            .init(scope: nil, key: "other", viewport: sibling, center: false, atEnd: false),
        ]
        // Each request tracks the target's nearest scrolling parent.
        for reveal in rt.scrollRequestsState.reveals {
            try #require(rt.mountedRevealTarget(reveal) != nil)
        }
        rt.finishKeeps(cut: false)
        #expect(rt.scrollRequestsState.reveals.map { $0.key } == ["target"])
        rt.slice2State.scrollSlacks[hold] = nil
        rt.finishKeeps(cut: false)
        #expect(rt.scrollRequestsState.reveals.isEmpty)
    }

    @Test(arguments: [false, true])
    func heldSpaceUsesOneDeadlineAndSurvivesVirtualLayout(native: Bool) throws {
        let rt = make(native: native)
        let path = try open(rt, native: native)
        let before = try #require(rt.slice2State.scrollSlacks[path]?.height)
        let wake = try #require(rt.nextWakeDeadline(after: rt.currentTime))
        #expect(wake > rt.currentTime + 0.02 && wake <= rt.currentTime + ScrollSlack.slackWait + 0.0001)
        #expect(rt.motionWakeDeadline() == wake)
        tick(rt, native: native, at: rt.currentTime + 0.01)
        #expect(!rt.isAnimating)
        rt.commitFor(why: CommitWhy.virtual, at: rt.currentTime, cut: true)
        let held = try #require(rt.slice2State.scrollSlacks[path])
        #expect(abs(held.height - before) < 0.5)
        tick(rt, native: native, at: wake)
        #expect(rt.isAnimating)
        #expect(rt.slice2State.scrollSlacks[path]?.phase == .closing(acc: 0))
        for _ in 0..<240 {
            if !rt.isAnimating && rt.nextWakeDeadline(after: rt.currentTime) == nil { break }
            tick(rt, native: native)
        }
        #expect(rt.slice2State.scrollSlacks[path]?.height == 0)
        #expect(rt.slackHoldWakeAt() == nil)
    }

    @Test(arguments: [false, true])
    func implicitInstantKeepsTheWaitAndExplicitInstantWinsInEitherOrder(explicitFirst: Bool) throws {
        let rt = make(readsScroll: true)
        let path = try open(rt)
        let before = try #require(rt.slice2State.scrollSlacks[path])
        // Reading the offset forces an immediate geometry refresh on
        // keyboard scroll, independent of an explicit animation request.
        rt.finishBuiltInKeyScroll(path: path, at: rt.currentTime)
        #expect(rt.pendingCommitKind == .instant)
        rt.commitFor(why: CommitWhy.virtual, at: rt.currentTime, cut: false)
        let held = try #require(rt.slice2State.scrollSlacks[path])
        #expect(abs(held.height - before.height) < 0.5)
        #expect(held.holdWakeAt == before.holdWakeAt)

        if explicitFirst { rt.update { _, tx in tx.instant() } }
        rt.finishBuiltInKeyScroll(path: path, at: rt.currentTime)
        if !explicitFirst { rt.update { _, tx in tx.instant() } }
        tick(rt, at: rt.currentTime + 0.001)
        #expect(rt.slice2State.scrollSlacks[path]?.height == 0)
        #expect(rt.slackHoldWakeAt() == nil)
    }

    @Test(arguments: [false, true])
    func movingAwayFromTheTailDropsTheGap(reveal: Bool) throws {
        let rt = make()
        let path = try open(rt)
        rt.update { _, tx in
            if reveal { tx.scrollIntoView("r0") }
            else { tx.scrollToInstant("scroll", x: 0, y: 0) }
        }
        tick(rt)
        #expect(rt.slice2State.scrollSlacks[path]?.height == 0)
        #expect(rt.slackHoldWakeAt() == nil)
        #expect(rt.scrollOffset(forKey: "scroll").y < 1)
    }

    @Test(arguments: [false, true])
    func zeroDeltaUnhideDoesNotStrandExpiredWait(advanceWhileHidden: Bool) throws {
        let rt = make()
        let path = try open(rt)
        rt.update { state, _ in state.hidden = true }
        tick(rt, at: rt.currentTime)
        #expect(rt.slackHoldWakeAt() == nil)
        if advanceWhileHidden { tick(rt, at: rt.currentTime + 0.25) }
        rt.update { state, _ in state.hidden = false }
        tick(rt, at: rt.currentTime)
        for _ in 0..<240 {
            if rt.isAnimating { tick(rt) }
            else if let due = rt.nextWakeDeadline(after: rt.currentTime) { tick(rt, at: due) }
            else { break }
        }
        #expect(rt.slice2State.scrollSlacks[path]?.height == 0)
    }

    @Test func positiveWaitAndSignedClosureRespectExactBoundary() {
        var slack = ScrollSlack(track: GrowTrack(h: 52), phase: .held(grewAt: 0.11))
        let due = 0.11 + ScrollSlack.slackWait
        #expect(slack.holdWakeAt == due)
        #expect(!slack.moving)
        slack.settle(growing: false, now: due.nextDown, dt: 0, spec: .default)
        #expect(slack.moving && slack.holdWakeAt == nil)
        #expect(slack.height == 52)
        slack.stepEdges(SIMD2(0, 200), held: true, short: 0, limit: 1_000,
                        offset: 500, grown: 0, growing: false, now: 1)
        slack.stepEdges(SIMD2(0, 120), held: true, short: 0, limit: 1_000,
                        offset: 500, grown: 5, growing: true, now: 1)
        #expect(slack.height == -33)
        for i in 0..<240 {
            slack.settle(growing: true, now: 1 + Double(i) / 120, dt: 1.0 / 120, spec: .default)
            #expect(slack.track.mask == 0)
        }
        #expect(slack.height == 0 && !slack.moving)
    }

    @Test func manualMovementAbsorbsSignedGapsWithoutJumping() {
        var slack = ScrollSlack(track: GrowTrack(h: 32), phase: .held(grewAt: 1), stepped: true)
        #expect(slack.fold(into: 80, maximum: 100) == 100)
        #expect(slack.height == 12 && !slack.moving)
        #expect(slack.fold(into: 35, maximum: 100) == 47)
        #expect(slack.height == 0 && slack.holdWakeAt == nil)
        slack.track.h = -20
        #expect(slack.fold(into: 50, maximum: 100) == 30)
        #expect(slack.height == 0)
        slack.track.h = -12
        #expect(slack.cancelNegative() == -12)
        #expect(slack.height == 0 && !slack.moving)
    }
}
