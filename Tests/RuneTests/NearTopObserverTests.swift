import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Scroll threshold delivery")
struct NearTopObserverTests {
    private struct State {
        var visible = true
        var near: [Bool] = []
        var threshold: Float
        var erased: Bool
    }

    private func runtime(threshold: Float = 80, erased: Bool = false) -> Runtime<State> {
        let rt = Runtime(state: State(threshold: threshold, erased: erased), viewport: Vec2(200, 140)) { state, _ in
            let viewport: El<State> = col().key("scroll").sizeFull().scrollY()
                .child(el().size(180, 620))
                .onNearTop(900) { _, _ in Issue.record("Replaced observer fired") }
            if !state.visible { return el().sizeFull() }
            if state.erased {
                return viewport.onNearTopHandler(state.threshold, .new { (s: inout State, near) in
                    s.near.append(near)
                    return false
                })
            }
            return viewport.onNearTopIf(state.threshold) { state, near in
                state.near.append(near)
                return false
            }
        }
        _ = rt.renderFrame(at: 0)
        return rt
    }

    private func settle(_ rt: Runtime<State>, y: Float? = nil) {
        if let y { rt.updateIf { _, tx in tx.scrollToY("scroll", y); return false } }
        for _ in 0..<3 { _ = rt.renderFrame(at: rt.currentTime + 1 / 120) }
    }

    @Test(arguments: [false, true])
    func firstReportAndStrictCrossingsWithoutRebuild(erased: Bool) {
        let rt = runtime(erased: erased)
        #expect(rt.hasPendingInput && rt.isStale)
        #expect(rt.state.near.isEmpty)
        settle(rt)
        let commits = rt.commitCount
        settle(rt, y: 79.75)
        #expect(rt.state.near == [true])
        settle(rt, y: 80)
        settle(rt, y: 320)
        #expect(rt.state.near == [true, false])
        settle(rt, y: 79.75)
        #expect(rt.state.near == [true, false, true])
        #expect(rt.commitCount == commits)
        rt.update { state, _ in state.threshold = 79 }
        settle(rt)
        #expect(rt.state.near == [true, false, true, false])
        // Complete the exit before remounting. A fading viewport can
        // reclaim its camera and its last report if immediately revived.
        rt.update { state, tx in
            state.visible = false
            tx.instant()
        }
        settle(rt)
        rt.update { state, _ in state.visible = true }
        settle(rt)
        #expect(rt.state.near.count == 5)
    }

    @Test func removingScrollAxesForgetsObserversEvenWhenTheKeyRemainsMounted() {
        struct Reports {
            var scrolls = true
            var near: [Bool] = []
            var at: [Bool] = []
            var far: [Bool] = []
        }
        let rt = Runtime(state: Reports(), viewport: Vec2(200, 140)) { model, _ in
            let node: El<Reports> = col().sizeFull().key("same").child(el().size(180, 620).shrink(0))
                .onNearTopIf(80) { $0.near.append($1); return false }
                .onAtBottomIf { $0.at.append($1); return false }
                .onFarFromBottomIf(80) { $0.far.append($1); return false }
            return model.scrolls ? node.scrollY() : node
        }
        for i in 0..<3 { _ = rt.renderFrame(at: Double(i) / 60) }
        #expect(rt.state.near == [true] && rt.state.at == [false] && rt.state.far == [true])
        rt.update { model, tx in model.scrolls = false; tx.instant() }
        for i in 3..<6 { _ = rt.renderFrame(at: Double(i) / 60) }
        #expect(rt.nearTopStates.isEmpty && rt.atBottomStates.isEmpty && rt.farFromBottomStates.isEmpty)
        rt.update { model, tx in model.scrolls = true; tx.instant() }
        for i in 6..<9 { _ = rt.renderFrame(at: Double(i) / 60) }
        #expect(rt.state.near == [true, true] && rt.state.at == [false, false] && rt.state.far == [true, true])
    }

    @Test func nonPositiveAndNaNMeansZero() {
        for threshold: Float in [0, -7, .nan] {
            let rt = runtime(threshold: threshold)
            settle(rt)
            settle(rt, y: 80)
            settle(rt, y: 0)
            #expect(rt.state.near == [false])
        }
    }

    @Test func unconditionalReportRequestsOneViewCommitPerChange() {
        let rt = Runtime(state: [Bool](), viewport: Vec2(200, 140)) { _, _ in
            col().key("scroll").sizeFull().scrollY().child(el().size(180, 620))
                .onNearTop(80) { $0.append($1) }
        }
        for i in 0..<3 { _ = rt.renderFrame(at: Double(i) / 60) }
        #expect(rt.state == [true])
        let commits = rt.commitCount
        rt.updateIf { _, tx in tx.scrollToY("scroll", 200); return false }
        for i in 3..<8 { _ = rt.renderFrame(at: Double(i) / 60) }
        #expect(rt.state == [true, false])
        #expect(rt.commitCount == commits + 1)
    }

    @Test func floatingPointCutsPreserveTheStrictFarComparison() {
        let values: [Double] = [0, .leastNonzeroMagnitude, 0.25, 5.25, 1e10, 1e27, 1e120, .greatestFiniteMagnitude]
        for maximum in values {
            for threshold in values {
                let cut = farFromBottomOffsetCut(maximum, threshold)
                let probes = [cut.nextDown, cut, cut.nextUp, 0, maximum - threshold, maximum]
                for y in probes where y.isFinite {
                    let far = maximum - y > threshold
                    #expect(far == (y < cut))
                }
            }
        }
    }
}

#if DEBUG
extension NearTopObserverTests {
    @Test func verifierChecksDrawnRectDestinationsBySource() {
        let xywh = Live<SIMD4<Float>>(.zero)
        let box = Live<MotionRect>(.zeroValue)
        let first = El<Int>().drawnRectInto(xywh)
        let rectangle = El<Int>().drawnRectInto(box)
        func equal(_ x: El<Int>, _ y: El<Int>) -> Bool {
            MemoDifference.first(x, y, state: 0) == nil
        }
        #expect(equal(first, El<Int>().drawnRectInto(xywh)))
        #expect(equal(rectangle, El<Int>().drawnRectInto(box)))
        #expect(!equal(first, rectangle))
        #expect(!equal(first, El<Int>().drawnRectInto(Live<SIMD4<Float>>(.zero))))
        #expect(!equal(rectangle, El<Int>().drawnRectInto(Live<MotionRect>(.zeroValue))))
    }

    @Test func verifierChecksTheValueAndPresenceOfThresholds() {
        let report = ScrollBoolHandler.new { (_: inout Int, _: Bool) in false }
        let viewport = El<Int>().scrollY()
        let first = viewport.onNearTopHandler(80, report)
        let same = viewport.onNearTopIfHandler(80, report)
        let changed = viewport.onNearTopIfHandler(81, report)
        #expect(MemoDifference.first(first, same, state: 0) == nil)
        #expect(MemoDifference.first(first, changed, state: 0)?.kind == "handlers")
        #expect(MemoDifference.first(first, viewport, state: 0)?.kind == "handlers")
    }
}
#endif
