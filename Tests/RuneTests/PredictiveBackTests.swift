// crates/rune/src/runtime/input/focus/back_gesture_tests.rs
import Testing
@testable import Rune

@Suite("Predictive Back")
struct PredictiveBackTests {
    @Test func phasesNormalizeCoordinatesAndProgressBeforeDelivery() {
        let rt = App(title: "Swipe", state: [BackGestureEvent]()) { _, _ in el() }
            .onBackGesture { log, event, _ in log.append(event); return true }
            .headlessRuntime(size: Vec2(200, 500))
        #expect(rt.hasBackGestureHandler())
        #expect(BackSwipeEdge.fromAndroidEdge(1) == .right)
        #expect(BackSwipeEdge.fromAndroidEdge(0) == .left)
        #expect(BackSwipeEdge.fromAndroidEdge(-1) == .left)
        #expect(rt.handleBackGesture(.started(touchY: -.infinity, edge: .left)))
        #expect(!rt.backGesture(.progressed(progress: .nan, touchY: 4, edge: .left)))
        #expect(rt.backGesture(.progressed(progress: -0.0, touchY: -0.0, edge: .left)))
        #expect(rt.backGesture(.progressed(progress: -.infinity, touchY: 20, edge: .left)))
        #expect(rt.backGesture(.progressed(progress: 0.25, touchY: 22.5, edge: .left)))
        #expect(rt.backGesture(.cancelled))
        #expect(rt.backGesture(.started(touchY: -2, edge: .right)))
        #expect(rt.backGesture(.progressed(progress: .infinity, touchY: .nan, edge: .right)))
        #expect(rt.backGesture(.committed))
        let log = rt.state
        #expect(log == [
            .started(touchY: 0, edge: .left), .progressed(progress: 0, touchY: 0, edge: .left),
            .progressed(progress: 0, touchY: 20, edge: .left),
            .progressed(progress: 0.25, touchY: 22.5, edge: .left), .cancelled,
            .started(touchY: -2, edge: .right), .progressed(progress: 1, touchY: 0, edge: .right),
            .committed
        ])
        #expect(log[1].progress?.bitPattern == 0 && log[1].touchY?.bitPattern == 0)
        #expect(log.last?.isCommit == true && log.last?.edge == nil)
    }

    @Test func topmostAndEscapeBandPrecedenceThenApp() {
        struct State {
            var modal = false, disabled = false, prioritized = false
            var consume = "top", hits: [String] = []
            mutating func hit(_ name: String) -> Bool { hits.append(name); return consume == name }
        }
        let rt = App(title: "Order", state: State()) { state, _ in
            var root: El<State> = col().sizeFull()
                .onBackGesture { s, _, _ in s.hit("root") }
                .child(el().key("low").size(32, 20).escapeBand(state.prioritized ? .popover : .default)
                    .onBackGesture { s, _, _ in s.hit("low") })
                .child(el().key("top").size(32, 20).disabled(state.disabled)
                    .onBackGesture { s, _, _ in s.hit("top") })
            if state.modal {
                root = root.child(el().key("modal").size(100, 100).modalTrap()
                    .onBackGesture { s, _, _ in s.hit("modal") })
            }
            return root
        }.onBackGesture { s, _, _ in s.hit("app") }.headlessRuntime(size: Vec2(200, 300))
        func route(_ consume: String, _ hits: [String], disabled: Bool = false, modal: Bool = false, prioritized: Bool = false) {
            rt.update { s, tx in
                s = State(modal: modal, disabled: disabled, prioritized: prioritized, consume: consume)
                tx.settle()
            }
            _ = rt.frame(at: 0)
            let handled = rt.backGesture(.committed)
            #expect(handled == hits.contains(consume))
            #expect(rt.state.hits == hits)
        }
        route("top", ["top"])
        route("low", ["top", "low"])
        route("root", ["top", "low", "root"])
        route("app", ["top", "low", "root", "app"])
        route("none", ["top", "low", "root", "app"])
        route("low", ["low"], prioritized: true)
        route("low", ["low"], disabled: true)
        route("modal", ["modal"], modal: true)
        route("app", ["modal", "app"], modal: true)
    }

    @Test func nestedDeliveryIsBlockedAndLiveOnlySkipsRebuild() {
        var builds = 0
        weak var active: Runtime<Int>?
        let rt = Runtime(state: 0, viewport: Vec2(120, 120)) { _, _ in
            builds += 1
            return el().sizeFull().onBackGesture { value, _, tx in
                #expect(active?.handleBackGesture(.committed) == false)
                value += 1
                tx.liveOnly()
                return true
            }
        }
        active = rt
        _ = rt.frame(at: 0)
        #expect(rt.hasBackGestureHandler())
        let before = builds
        #expect(rt.backGesture(.progressed(progress: 0.5, touchY: 80, edge: .left)))
        _ = rt.frame(at: 0)
        #expect(rt.state == 1 && builds == before)
        #expect(!rt.inBackGesture)
    }

    @Test func decliningDoesNotSuppressAppCommitAndPanicsStopFallback() {
        var builds = 0
        let rt = App(title: "Back", state: 0) { _, _ in
            builds += 1
            return el().onBackGesture { state, _, tx in
                if state > 0 { tx.reportPanic("cancelled") }
                tx.localOnly()
                tx.liveOnly()
                return false
            }
        }.onBackGesture { state, _, _ in state += 1; return true }
            .headlessRuntime(size: Vec2(200, 100))
        rt.recoverPanics(true)
        _ = rt.frame(at: 0)
        let before = builds
        #expect(rt.backGesture(.committed))
        _ = rt.frame(at: 0)
        #expect(rt.state == 1 && builds > before)
        #expect(!rt.backGesture(.cancelled))
        #expect(rt.isPanicked && rt.panicReport?.phase == .handler)
        #expect(!rt.hasBackGestureHandler() && !rt.inBackGesture)
        #expect(rt.state == 1)
    }

    @Test func hiddenInertAndDisabledAreNotEligibleButEscapeIs() {
        let rt = Runtime(state: false, viewport: Vec2(120, 120)) { visible, _ in
            var root: El<Bool> = col()
                .child(el().hidden().onBackGesture { _, _, _ in true })
                .child(el().inert().onBackGesture { _, _, _ in true })
                .child(el().disabled().onBackGesture { _, _, _ in true })
            if visible { root = root.child(el().onEscape { _, _ in }) }
            return root
        }
        _ = rt.frame(at: 0)
        #expect(!rt.hasBackGestureHandler())
        #expect(!rt.handleBackGesture(.committed))
        rt.update { s, _ in s = true }
        _ = rt.frame(at: 0.2)
        #expect(rt.hasBackGestureHandler())
        #expect(!rt.handleBackGesture(.committed))
    }
}
