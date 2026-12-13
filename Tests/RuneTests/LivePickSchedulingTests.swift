// crates/rune/src/el/tx/pick_live_only_tests.rs
// crates/rune/src/runtime/live_only_tests.rs
import Foundation
import Testing
@testable import Rune
import RuneMotion

@Suite("Live-only transactions and the frame that consumes them")
struct LivePickSchedulingTests {
    private struct Model {
        var answers = 0
        var found = false
        var mode = 0
        var mutate = false
        var label = ""
        var alpha = Live<Float>(1)
        var shifted = false
        var edit = TextEdit()
    }

    private func picks() -> Runtime<Model> {
        let rt = Runtime(state: Model(), viewport: Vec2(200, 80), pixelScale: 2) { state, _ in
            col().key("root").sizeFull()
                .child(el().key("box").size(40, 20))
                .child(text(state.label).key("label"))
        }
        rt.poll = { state, _, tx in
            if state.mode != 0 {
                tx.elementAt(10, 10) { (s: inout Model, picked, tx) in
                    s.answers += 1
                    s.found = picked?.key == "box"
                    if s.mode == 3 && s.mutate {
                        s.mutate = false
                        s.label = "hit-\(s.answers)"
                    } else if s.mode != 1 {
                        tx.liveOnly()
                    }
                }
            }
            return false
        }
        rt.checkLiveOnly(false)
        for _ in 0..<3 { rt.frameStep(dt: 1.0 / 60) }
        return rt
    }

    @Test func pollReadCallbacksChooseTheirOwnRebuildPolicy() {
        let rt = picks()
        for (mode, frames, answers, views) in [(0, 10, 0, 0), (1, 10, 10, 10), (2, 20, 20, 0)] {
            rt.state.mode = mode
            let a0 = rt.state.answers
            let v0 = rt.viewCommitCount
            for _ in 0..<frames { rt.frameStep(dt: 1.0 / 60) }
            #expect(rt.state.answers - a0 == answers)
            #expect(Int(rt.viewCommitCount - v0) == views)
            if mode != 0 { #expect(rt.state.found) }
            #expect(!rt.needsCommit)
        }
        rt.state.mode = 3
        let before = rt.viewCommitCount
        for _ in 0..<10 { rt.frameStep(dt: 1.0 / 60) }
        #expect(rt.viewCommitCount == before)
        rt.state.mutate = true
        rt.frameStep(dt: 1.0 / 60)
        #expect(rt.state.label.hasPrefix("hit-"))
        #expect(rt.viewCommitCount == before + 1)
        for _ in 0..<10 { rt.frameStep(dt: 1.0 / 60) }
        #expect(rt.viewCommitCount == before + 1)
    }

    @Test func liveReadsPreserveEffectsFocusAndOuterAnimatedCommits() throws {
        let rt = Runtime(state: Model(), viewport: Vec2(200, 160), pixelScale: 1) { state, _ in
            col().size(200, 160)
                .child(el().key("box").mt(state.shifted ? 40 : 0).size(40, 20).bg(.white)
                    .animateLayout(Spring(duration: 0.4, bounce: 0))
                    .liveOpacity(state.alpha.binding))
                .child(textInput(key: "field", \Model.edit).size(120, 24))
                .child(col().key("scroll").size(120, 60).scrollY()
                    .child(el().wFull().h(200)))
        }
        rt.checkLiveOnly(false)
        _ = rt.frame(at: 0)
        let before = rt.viewCommitCount
        let scroll = rt.updateIf { _, tx in
            tx.elementAt(10, 10) { (state: inout Model, picked, tx) in
                #expect(picked?.key == "box")
                state.answers += 1
                state.alpha.set(0.25)
                tx.liveOnly()
                tx.wakeAfter(0.05)
                tx.scrollToInstant("scroll", x: 0, y: 40)
                tx.setTitle("picked")
            }
            return false
        }
        #expect(scroll && !rt.needsCommit)
        rt.frameStep(dt: 1.0 / 60)
        #expect(rt.state.answers == 1)
        #expect(rt.viewCommitCount == before)
        #expect(rt.wakeDeadline() != nil)
        #expect(abs(rt.scrollOffset(forKey: "scroll").y - 40) < 1e-3)
        #expect(rt.element(byKey: "box")?.opacity == 0.25)
        #expect(rt.windowTitle == "picked")
        let focus = rt.updateIf { _, tx in
            tx.elementAt(10, 10) { (_: inout Model, _, tx) in
                tx.liveOnly()
                tx.focus("field", focusVisible: true)
            }
            return false
        }
        #expect(focus && rt.needsCommit)
        rt.frameStep(dt: 1.0 / 60)
        // Already mounted fields synchronize before the view is rebuilt.
        #expect(rt.viewCommitCount == before + 1)
        #expect(rt.focusedKey == "field")
        #expect(rt.state.edit.focused)
        rt.update { state, tx in
            state.shifted = true
            tx.animated()
            tx.elementAt(10, 10) { (_: inout Model, _, tx) in
                tx.instant()
                tx.liveOnly()
            }
        }
        rt.frameStep(dt: 1.0 / 60)
        let box = try #require(rt.element(byKey: "box"))
        #expect(rt.isAnimating)
        #expect(box.rect[1] < 39)
    }

    @Test func typedErasedAndNestedReadsRespectIndependentTransactions() {
        let rt = picks()
        let views = rt.viewCommitCount
        let stale = rt.updateIf { _, tx in
            tx.elementAtWith(10, 10, pick: .default) { (s: inout Model, item, tx) in
                #expect(item != nil)
                s.answers += 1
                tx.liveOnly()
            }
            tx.elementAtIn("root", x: 10, y: 10) { (s: inout Model, item, tx) in
                #expect(item != nil)
                s.answers += 1
                tx.liveOnly()
            }
            tx.elementAtErased(10, 10) { access, item, tx in
                #expect(item != nil)
                access.downcast(Model.self) { $0.answers += 1 }
                tx.liveOnly()
            }
            tx.elementsAt(10, 10) { (s: inout Model, items, tx) in
                #expect(!items.isEmpty)
                s.answers += 1
                tx.liveOnly()
            }
            tx.readLayout("box") { (s: inout Model, item, tx) in
                #expect(item != nil)
                s.answers += 1
                tx.liveOnly()
            }
            tx.readPresented("box") { (s: inout Model, item, tx) in
                #expect(item != nil)
                s.answers += 1
                tx.liveOnly()
            }
            tx.readElements { (s: inout Model, items, tx) in
                #expect(!items.isEmpty)
                s.answers += 1
                tx.liveOnly()
            }
            tx.readFrameDamage { (s: inout Model, _, tx) in
                s.answers += 1
                tx.liveOnly()
            }
            return false
        }
        #expect(!stale && !rt.needsCommit)
        #expect(rt.state.answers == 8)
        rt.frameStep(dt: 1.0 / 60)
        #expect(rt.viewCommitCount == views)
        for liveFirst in [true, false] {
            let before = rt.viewCommitCount
            let mixed = rt.updateIf { _, tx in
                for live in [liveFirst, !liveFirst] {
                    tx.elementAt(10, 10) { (s: inout Model, _, tx) in
                        if live { tx.liveOnly() }
                        else { s.answers += 1 }
                    }
                }
                return false
            }
            #expect(mixed && rt.needsCommit)
            rt.frameStep(dt: 1.0 / 60)
            #expect(rt.viewCommitCount == before + 1)
        }
        let nested = rt.updateIf { _, tx in
            tx.elementAt(10, 10) { (_: inout Model, _, tx) in
                tx.liveOnly()
                tx.elementAt(10, 10) { (s: inout Model, item, tx) in
                    #expect(item != nil)
                    s.answers += 10
                    tx.liveOnly()
                }
            }
            return false
        }
        #expect(nested && !rt.needsCommit)
        let before = rt.viewCommitCount
        #expect(rt.state.answers == 10)
        rt.frameStep(dt: 1.0 / 60)
        #expect(rt.state.answers == 20)
        #expect(rt.viewCommitCount == before)
    }

    @Test func restingWakeAndRecoveredFailureSeeOnlyTheReadThatActuallyRan() {
        let rt = picks()
        rt.state.mode = 2
        #expect(rt.restingWake() == false)
        #expect(!rt.needsCommit)
        rt.state.mode = 1
        #expect(rt.restingWake() == true)
        #expect(rt.needsCommit)
        rt.state.mode = 0
        rt.frameStep(dt: 1.0 / 60)
        #expect(rt.state.answers == 2)
        rt.recoverPanics(true)
        let failed = rt.updateIf { _, tx in
            tx.elementAt(10, 10) { (_: inout Model, _, tx) in
                tx.liveOnly()
                tx.reportPanic("failed read")
            }
            tx.elementAt(10, 10) { (s: inout Model, _, tx) in
                s.answers += 1
                tx.liveOnly()
            }
            return false
        }
        #expect(failed && rt.isPanicked && rt.needsCommit)
        #expect(rt.state.answers == 2)
    }

    @Test func keyboardReleaseAndWheelWithoutSubscriptionsRestImmediately() {
        let rt = Runtime(state: 0, viewport: Vec2(200, 200), pixelScale: 1, onKey: { s, _, tx in
            s += 1
            tx.liveOnly()
            return true
        }) { _, _ in
            el().sizeFull().child(el().key("target").size(100, 100).focusable(true)
                .onPhysicalInput { state, event, tx in
                    guard case .key(_, _, false, _, _, _) = event else { return false }
                    state += 1
                    tx.liveOnly()
                    return true
                }
                .onWheel { state, _, tx in
                    state += 1
                    tx.liveOnly()
                    return true
                })
        }
        rt.checkLiveOnly(false)
        _ = rt.frame(at: 0)
        rt.pointerDown(at: Vec2(50, 50), at: 0)
        rt.pointerUp(at: Vec2(50, 50), at: 0)
        for _ in 0..<60 { rt.frameStep(dt: 1.0 / 120) }
        let before = rt.commitCount
        for index in 0..<3 {
            switch index {
            case 0:
                _ = rt.physicalWithFallback(
                    .key(key: .keyJ, mods: .none, pressed: true, repeat: false),
                    fallback: KeyEvent(key: .text("j")), at: rt.currentTime)
            case 1:
                let handled = rt.physicalWithFallback(
                    .key(key: .shiftLeft, mods: .none, pressed: false, repeat: false),
                    fallback: nil, at: rt.currentTime)
                #expect(handled && !rt.livePending)
            default:
                rt.wheel(WheelEvent(dx: 0, dy: -20), at: Vec2(50, 50), now: rt.currentTime)
            }
            rt.frameStep(dt: 1.0 / 120)
            #expect(rt.state == index + 1)
            #expect(rt.commitCount == before)
            #expect(!rt.livePending)
            #expect(rt.rests())
        }
    }

    @Test func publishedLiveValuesAndFixedPixelsConsumeOneFramePerTick() throws {
        struct State {
            var step = 0
            var publishOffset = false
            var publishPixel = false
            var offset = Live<Vec2>(.zero)
            var pixels = Pixels.fromRGBA(width: 2, height: 2, rgba: [UInt8](repeating: 255, count: 16))
        }
        let rt = Runtime(state: State(), viewport: Vec2(100, 100), pixelScale: 1) { state, _ in
            el().sizeFull()
                .child(el().key("sprite").size(20, 20).liveOffset(state.offset.binding))
                .child(el().key("bitmap").size(20, 20).pixels(state.pixels))
        }
        rt.poll = { state, _, _ in
            if state.publishOffset {
                state.publishOffset = false
                state.step += 1
                state.offset.set(Vec2(Float(state.step * 4), 0))
            }
            if state.publishPixel {
                state.publishPixel = false
                state.step += 1
                state.pixels.set(width: 2, height: 2, rgba: [UInt8](repeating: UInt8(state.step), count: 16))
            }
            return false
        }
        _ = rt.frame(at: 0)
        let before = rt.commitCount
        #expect(!rt.livePending)
        for step in 1...8 {
            rt.state.publishOffset = step <= 5
            rt.state.publishPixel = step > 5
            rt.frameStep(dt: 0.04)
            #expect(!rt.isAnimating && !rt.livePending)
            #expect(rt.commitCount == before)
            if step <= 5 {
                let sprite = try #require(rt.element(byKey: "sprite"))
                #expect(abs(sprite.rect[0] - Float(step * 4)) < 0.01)
            }
        }
        rt.setLiveVisible(false)
        rt.state.offset.set(Vec2(99, 0))
        rt.frameStep(dt: 0.04)
        #expect(!rt.livePending)
        rt.setLiveVisible(true)
        #expect(rt.livePending)
    }
}
