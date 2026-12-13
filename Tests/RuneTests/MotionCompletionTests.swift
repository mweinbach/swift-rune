import Testing
@testable import Rune

@Suite("Animation completion observers")
struct MotionCompletionTests {
    private struct State {
        var mounted = true
        var moved = false
        var width: Float = 60
        var opacity: Float = 1
        var token: UInt64 = 11
        var element: [Int] = []
        var once: [Int] = []
        var order: [Int] = []
        var polled = false

        mutating func log(_ value: UInt64, finished: Bool, once oneShot: Bool) {
            let n = Int(value) * (finished ? 1 : -1)
            if oneShot { once.append(n) } else { element.append(n) }
            order.append(oneShot ? -Int(value) : Int(value))
        }
    }

    private func pane(duration: Float = 0.12, exit: Bool = false, token: UInt64 = 11) -> Runtime<State> {
        let runtime = Runtime<State>(state: State(token: token), viewport: Vec2(200, 120)) { state, _ in
            var root: El<State> = col().sizeFull()
            if state.mounted {
                var card: El<State> = el().key("card").size(state.width, 40).opacity(state.opacity)
                    .opacityMotion(Anim<Float>(curve: .linear(duration)).completion(state.token))
                    .frameMotion(Anim<Float>(curve: .linear(0.12)).completion(22))
                    .onAnimComplete { s, token, finished, _ in s.log(token, finished: finished, once: false) }
                if exit { card = card.transition(.opacity) }
                root = root.child(card)
            }
            if state.polled { root = root.child(el().key("after").size(40, 20)) }
            return root
        }
        _ = runtime.renderFrame(at: 0)
        return runtime
    }

    private func finish(_ rt: Runtime<State>, from start: Double, reference: Bool = false) {
        for i in 0...240 {
            let time = start + Double(i) / 120
            if reference { _ = rt.frame(at: time) } else { _ = rt.renderFrame(at: time) }
            if !rt.isAnimating && !rt.hasPendingCommit { return }
        }
        Issue.record("Completion dispatch did not reach rest")
    }

    @Test(arguments: [false, true])
    func naturalSettleAndDrain(reference: Bool) {
        let rt = pane()
        #expect(rt.motionEvents().isEmpty)
        rt.update(at: 0.01) { s, tx in
            s.width = 140
            s.opacity = 0.25
            tx.onAnimComplete(11) { (s: inout State, finished, _) in s.log(11, finished: finished, once: true) }
            tx.onAnimCompleteErased(22) { access, finished, _ in
                access.downcast(State.self) { $0.log(22, finished: finished, once: true) }
            }
        }
        finish(rt, from: 0.01, reference: reference)
        #expect(rt.state.element.sorted() == [11, 22])
        #expect(rt.state.once.sorted() == [11, 22])
        #expect(rt.state.order == [-11, 11, -22, 22] || rt.state.order == [-22, 22, -11, 11])
        #expect(rt.motionCompletions?.pendingCallbackCount == 0)
        let snapshot = rt.motionEvents()
        let events = rt.takeMotionEvents()
        #expect(Array(snapshot) == events)
        #expect(events.count == 2)
        #expect(rt.takeMotionEvents().isEmpty)
        #expect(rt.motionEvents().isEmpty)
    }

    @Test(arguments: [false, true])
    func retargetDeliversCanceledThenFinishedFIFO(reuse: Bool) {
        let rt = pane(duration: 0.3)
        rt.update(at: 0.01) { s, tx in
            s.opacity = 0.3
            tx.onAnimComplete(11) { (s: inout State, finished, _) in s.log(1, finished: finished, once: true) }
        }
        _ = rt.renderFrame(at: 0.01)
        _ = rt.renderFrame(at: 0.08)
        #expect(rt.isAnimating)
        let next: UInt64 = reuse ? 11 : 12
        rt.update(at: 0.09) { s, tx in
            s.token = next
            s.opacity = 0.9
            tx.onAnimComplete(next) { (s: inout State, finished, _) in s.log(2, finished: finished, once: true) }
        }
        finish(rt, from: 0.09)
        #expect(rt.state.element == [-11, Int(next)])
        #expect(rt.state.once == [-1, 2])
        #expect(rt.motionCompletions?.pendingCallbackCount == 0)
        #expect(rt.takeMotionEvents().count == 2)
    }

    @Test func reducedSpatialMotionCompletesBeforeReturningToRest() {
        let rt = Runtime<State>(state: State(), viewport: Vec2(200, 120)) { state, _ in
            let moved = state.moved
            var box: El<State> = el().key("box").size(moved ? 120 : 60, 40)
                .offset(moved ? 40 : 0, 0).scale(moved ? 1.25 : 1)
                .rotate(moved ? 0.5 : 0).rotateY(moved ? 0.6 : 0).blur(moved ? 4 : 0)
            box = box.frameMotion(Anim<Float>(curve: .smooth(0.4), delay: 1, token: 101))
                .offsetMotion(Anim<Vec2>(curve: .smooth(0.4), delay: 1, token: 102))
                .scaleMotion(Anim<Vec2>(curve: .smooth(0.4), delay: 1, token: 103))
                .rotateMotion(Anim<Float>(curve: .smooth(0.4), delay: 1, token: 104))
                .blurMotion(Anim<Blur>(curve: .smooth(0.4), delay: 1, token: 105))
                .rotateYMotion(Anim<Float>(curve: .smooth(0.4), delay: 1, token: 106))
            return col().sizeFull().child(box.onAnimComplete { s, token, finished, _ in
                s.log(token, finished: finished, once: false)
            })
        }
        rt.reducedMotion = true
        _ = rt.frame(at: 0)
        #expect(rt.motionEvents().isEmpty)
        rt.update(at: 0.01) { value, tx in
            value.moved = true
            for token in UInt64(101)...106 {
                tx.onAnimComplete(token) { (s: inout State, finished, _) in
                    s.log(token, finished: finished, once: true)
                }
            }
        }
        _ = rt.frame(at: 0.01)
        #expect(rt.isAnimating)
        #expect(rt.state.once.isEmpty && rt.state.element.isEmpty)
        _ = rt.frame(at: 0.01)
        #expect(!rt.isAnimating)
        #expect(rt.state.once.sorted() == Array(101...106))
        #expect(rt.state.element.sorted() == Array(101...106))
        #expect(rt.takeMotionEvents().count == 6)
        #expect(rt.motionCompletions?.pendingCallbackCount == 0)
        _ = rt.frame(at: 1.1)
        #expect(rt.motionEvents().isEmpty)
    }

    @Test(arguments: [false, true])
    func unmountCancelsExactlyOnce(withExit: Bool) {
        let rt = pane(duration: 2, exit: true)
        rt.update(at: 0.01) { s, tx in
            s.opacity = 0
            tx.onAnimComplete(11) { (s: inout State, finished, _) in s.log(11, finished: finished, once: true) }
        }
        _ = rt.renderFrame(at: 0.01)
        _ = rt.renderFrame(at: 0.03)
        #expect(rt.isAnimating)
        rt.update(at: 0.04) { s, tx in
            if !withExit { tx.instant() }
            s.mounted = false
        }
        finish(rt, from: 0.04)
        _ = rt.renderFrame(at: 3)
        #expect(rt.state.element.isEmpty)
        #expect(rt.state.once == [-11])
        #expect(rt.takeMotionEvents().count == 1)
        #expect(rt.motionCompletions?.pendingCallbackCount == 0)
    }

    @Test func completionMutationIsVisibleToPollAndCommit() {
        let rt = pane()
        rt.poll = { state, _, _ in
            guard !state.polled && state.element.contains(11) else { return false }
            state.polled = true
            return true
        }
        rt.update(at: 0.01) { state, _ in state.opacity = 0.2 }
        finish(rt, from: 0.01)
        #expect(rt.state.polled)
        #expect(rt.element(byKey: "after") != nil)
    }

    @Test func zeroTokenNeedsNoQueue() {
        let rt = pane(token: 0)
        rt.update(at: 0.01) { state, tx in
            state.opacity = 0.3
            tx.onAnimComplete(0) { (state: inout State, _, _) in state.once.append(0) }
        }
        finish(rt, from: 0.01)
        #expect(rt.state.once.isEmpty && rt.state.element.isEmpty)
        #expect(rt.motionCompletions == nil)
        #expect(rt.takeMotionEvents().isEmpty)
    }

    @Test func boundedQueueReleasesEvictedCallbacksAndPreservesEventOrder() throws {
        let rt = pane()
        let completions = MotionCompletions()
        final class Sentinel {}
        weak var evicted: Sentinel?
        for i in UInt64(1)...257 {
            let sentinel = Sentinel()
            if i == 1 { evicted = sentinel }
            completions.register(AnimationCompletionRequest(i) { _, _, _ in _ = sentinel })
            let event = MotionEvent.completed(token: i, node: NodeId(4), prop: Props.OPACITY.id, finished: true)
            completions.record(event, token: i, path: nil, finished: true)
        }
        #expect(evicted == nil)
        #expect(completions.pendingCallbackCount == 256)
        rt.motionCompletions = completions
        for i in UInt64(258)...3090 {
            let event = MotionEvent.completed(token: i, node: NodeId(4), prop: Props.OPACITY.id, finished: true)
            completions.record(event, token: i, path: nil, finished: true)
        }
        rt.rest()
        let events = rt.takeMotionEvents()
        #expect(events.count == 1024)
        #expect(events.first == .completed(token: 2067, node: NodeId(4), prop: Props.OPACITY.id, finished: true))
        #expect(events.last == .completed(token: 3090, node: NodeId(4), prop: Props.OPACITY.id, finished: true))
    }
}
