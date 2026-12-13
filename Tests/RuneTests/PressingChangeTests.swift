// crates/rune/src/runtime/input/pointer/pressing_change_tests.rs
import Testing
@testable import Rune

@Suite("Passive press ownership")
struct PressingChangeTests {
    private struct Model {
        var events: [String] = []
        var taps = 0
        var held = false
        var show = true
        var disabled = false
        var banner = false
        var revision = 0
    }

    private let p = Vec2(30, 25)

    private func runtime() -> Runtime<Model> {
        let rt = Runtime<Model>(state: Model(), viewport: Vec2(200, 160), pixelScale: 1) { state, _ in
            var root: El<Model> = col().size(200, 160)
            if state.banner { root = root.child(el().size(12, 5)) }
            if state.show {
                let revision = state.revision
                let control: El<Model> = el().key("switch").size(100, 50)
                    .onPress { model in model.taps += 1 }
                    .onPressingChange { model, held, _ in
                        model.held = held
                        model.events.append("\(revision):\(held)")
                    }
                    .child(el().key("thumb").size(state.held ? 36 : 24, 24).instantChanges())
                root = root.child(col().size(100, 50).disabled(state.disabled).child(control))
            }
            return root
        }
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func heldAppearanceTracksOwnershipAndIgnoresBoundaryCrossings() {
        let rt = runtime()
        rt.pointerDown(at: p, at: 0.1)
        #expect(rt.state.events.isEmpty)
        #expect(rt.hasPendingActions)
        _ = rt.frame(at: 0.2)
        #expect(rt.pressing() && rt.state.held && rt.state.taps == 0)
        #expect(rt.element(byKey: "thumb")?.rect[2] == 36)
        rt.pointerMove(to: Vec2(150, 120), at: 0.25)
        _ = rt.frame(at: 0.3)
        #expect(rt.state.events == ["0:true"])
        rt.pointerUp(at: Vec2(150, 120), at: 0.31)
        _ = rt.frame(at: 0.4)
        #expect(rt.state.events == ["0:true", "0:false"])
        #expect(!rt.pressing() && !rt.state.held && rt.state.taps == 0)
        #expect(rt.element(byKey: "thumb")?.rect[2] == 24)
        rt.pointerDown(at: p, at: 0.5)
        rt.pointerUp(at: p, at: 0.51)
        _ = rt.frame(at: 0.6)
        #expect(rt.state.taps == 1)
        #expect(rt.state.events == ["0:true", "0:false", "0:true", "0:false"])
    }

    @Test(arguments: ["mouse", "touch", "disabled", "unmounted", "stage"])
    func cancellationBalancesOnceWithoutReentry(_ reason: String) {
        let rt = runtime()
        if reason == "touch" { rt.touch(phase: .started, at: p, time: 0.1) }
        else { rt.pointerDown(at: p, at: 0.1) }
        _ = rt.frame(at: 0.11)
        #expect(rt.state.events == ["0:true"])
        switch reason {
        case "mouse": rt.cancelPointer(at: 0.2)
        case "touch": rt.touch(phase: .cancelled, at: p, time: 0.2)
        case "disabled": rt.update { $0.disabled = true; _ = $1 }
        case "unmounted": rt.update { $0.show = false; _ = $1 }
        default: rt.discardStageInput(at: 0.2)
        }
        _ = rt.frame(at: 0.25)
        _ = rt.frame(at: 0.3)
        #expect(rt.state.events == ["0:true", "0:false"])
        #expect(!rt.state.held)
        rt.pointerUp(at: p, at: 0.35)
        _ = rt.frame(at: 0.4)
        rt.update { s, _ in s.show = true; s.disabled = false }
        _ = rt.frame(at: 0.5)
        #expect(rt.state.events == ["0:true", "0:false"])
        if reason != "disabled" { #expect(rt.state.taps == 0) }
    }

    @Test func disabledAncestorsNeverObserveAndUnsentBeginsRetireWithStage() {
        let rt = runtime()
        rt.update { $0.disabled = true; _ = $1 }
        _ = rt.frame(at: 0.1)
        rt.pointerDown(at: p, at: 0.2)
        _ = rt.frame(at: 0.21)
        rt.pointerUp(at: p, at: 0.22)
        _ = rt.frame(at: 0.23)
        #expect(rt.state.events.isEmpty)
        rt.update { $0.disabled = false; _ = $1 }
        _ = rt.frame(at: 0.3)
        rt.pointerDown(at: p, at: 0.31)
        rt.discardStageInput(at: 0.32)
        _ = rt.frame(at: 0.33)
        #expect(rt.state.events.isEmpty)
        #expect(rt.pressingObservation == nil && rt.pendingPressEvents.isEmpty)
    }

    @Test func panicCleanupNeverCallsAHandlerOnTheFailingStack() {
        let rt = runtime()
        rt.pointerDown(at: p, at: 0.1)
        _ = rt.frame(at: 0.11)
        #expect(rt.state.events == ["0:true"])
        rt.handleCaughtPanic(.handler, message: "user callback", at: 0.12)
        #expect(rt.pressingObservation == nil && !rt.primaryPointerHeld)
        #expect(rt.state.events == ["0:true"])
        _ = rt.frame(at: 0.13)
        _ = rt.frame(at: 0.14)
        #expect(rt.state.events == ["0:true", "0:false"])
        #expect(!rt.state.held && rt.state.taps == 0)
    }

    @Test func observedEndsSurviveRepeatedCleanupButUnobservedBeginsDoNot() {
        let rt = runtime()
        rt.pointerDown(at: p, at: 0.1)
        _ = rt.frame(at: 0.11)
        rt.endPressingObservation()
        rt.discardStageInput(at: 0.12)
        rt.discardStageInput(at: 0.13)
        #expect(rt.state.events == ["0:true"])
        _ = rt.frame(at: 0.14)
        #expect(rt.state.events == ["0:true", "0:false"])
    }

    @Test func queuedBeginRebindsBeforeDispatchAndUnmountUsesLatestClosure() throws {
        let rt = runtime()
        rt.pointerDown(at: p, at: 0.1)
        let old = try #require(rt.pressedPath)
        rt.update { s, _ in s.banner = true; s.revision = 1 }
        rt.commitTree(at: 0.11, cut: false)
        let moved = try #require(rt.pressedPath)
        #expect(old != moved)
        #expect(rt.pressingObservation?.path == moved)
        #expect(rt.state.events.isEmpty)
        _ = rt.frame(at: 0.12)
        #expect(rt.state.events == ["1:true"])
        rt.update { $0.revision = 2; _ = $1 }
        _ = rt.frame(at: 0.13)
        rt.update { $0.show = false; _ = $1 }
        _ = rt.frame(at: 0.14)
        _ = rt.frame(at: 0.15)
        #expect(rt.state.events == ["1:true", "2:false"])
    }

    @Test func passiveCoverDoesNotInterceptAndErasedChainFollowsDragClaim() {
        let first = BoolHandler.new { (s: inout Model, inside, _) in s.events.append("a:\(inside)") }
        let second = BoolHandler.new { (s: inout Model, inside, _) in s.events.append("b:\(inside)") }
        var covered: [Bool] = []
        let rt = Runtime<Model>(state: Model(), viewport: Vec2(200, 120), pixelScale: 1) { _, _ in
            let card: El<Model> = el().key("card").size(100, 120)
                .onPress { $0.taps += 1 }
                .onPressingChangeHandler(first)
                .chainOnPressingChangeHandler(second)
            return row().size(200, 120).key("pager")
                .claimsDragAxis(true).onDrag { _, _, _ in }
                .onPressingChange { s, held, _ in s.events.append("parent:\(held)") }
                .child(card)
                .child(el().size(80, 80).absolute(x: 0, y: 0).onPressingChangeAny { v, _ in covered.append(v) })
        }
        _ = rt.frame(at: 0)
        rt.pointerDown(at: p, at: 0.1)
        rt.pointerUp(at: p, at: 0.12)
        _ = rt.frame(at: 0.2)
        #expect(rt.state.taps == 1 && covered.isEmpty)
        #expect(rt.state.events == ["a:true", "b:true", "a:false", "b:false"])
        rt.pointerDown(at: p, at: 0.3)
        _ = rt.frame(at: 0.32)
        rt.pointerMove(to: Vec2(95, 25), at: 0.34)
        _ = rt.frame(at: 0.36)
        #expect(Array(rt.state.events.suffix(3)) == ["a:false", "b:false", "parent:true"])
        rt.pointerUp(at: Vec2(95, 25), at: 0.4)
        _ = rt.frame(at: 0.42)
        #expect(rt.state.events.last == "parent:false")
        #expect(rt.state.taps == 1 && covered.isEmpty)
    }

    @Test func scrollTakeoverEndsTouchObservationAndTapRemainsUsable() {
        let rt = Runtime<Model>(state: Model(), viewport: Vec2(180, 160), pixelScale: 1) { _, _ in
            col().key("list").size(180, 160).scroll(stickBottom: false)
                .child(el().size(160, 100).key("switch").onPress { $0.taps += 1 }
                    .onPressingChange { s, held, _ in s.events.append("\(held)") })
                .child(el().size(160, 600))
        }
        _ = rt.frame(at: 0)
        let point = Vec2(50, 70)
        rt.touch(id: 1, phase: .started, at: point, time: 0.01)
        _ = rt.frame(at: 0.02)
        rt.touch(id: 1, phase: .ended, at: point, time: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.events == ["true", "false"] && rt.state.taps == 1)
        rt.touch(id: 2, phase: .started, at: point, time: 0.2)
        _ = rt.frame(at: 0.21)
        for i in 1...5 {
            rt.touch(id: 2, phase: .moved, at: Vec2(50, 70 - Float(i * 12)), time: 0.21 + Double(i) * 0.01)
        }
        _ = rt.frame(at: 0.27)
        #expect(rt.state.events == ["true", "false", "true", "false"])
        rt.touch(id: 2, phase: .ended, at: Vec2(50, 10), time: 0.28)
        _ = rt.frame(at: 0.29)
        #expect(rt.state.events.count == 4 && rt.state.taps == 1)
    }
}
