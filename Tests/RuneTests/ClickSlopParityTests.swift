import Testing
@testable import Rune
import RuneMotion

@Suite("Click slop across selectable text, memo reuse and multiple buttons")
struct ClickSlopParityTests {
    private struct State {
        var presses = 0
        var slop: Float = 2
        var clicks: [Int] = []
        var doubles: [Bool] = []
        var menus = 0
    }

    @Test func textDragsStartAtPressOnlyAfterSlopAndSuppressTheClick() throws {
        let rt = Runtime(state: State(), viewport: Vec2(320,120), pixelScale: 1) { _, _ in
            let phrase = "alpha beta gamma delta"
            return col().size(320,120)
                .child(el().key("custom").size(300,40).onClick { $0.presses += 1 }.clickSlop(10)
                    .child(text(phrase).key("custom-text").size(300,40).selectable()))
                .child(el().key("plain").size(300,40).onClick { $0.presses += 1 }
                    .child(text(phrase).key("plain-text").size(300,40).selectable()))
        }
        _ = rt.frame(at: 0)
        rt.pointerDown(at: Vec2(4,52), at: 0.01)
        rt.pointerMove(to: Vec2(44,52), at: 0.02)
        let baseline = try #require(rt.selectedText())
        rt.pointerUp(at: Vec2(44,52), at: 0.03)
        #expect(!baseline.isEmpty && rt.state.presses == 0)
        for (i, p) in [Vec2(10,12), Vec2(14,22), Vec2(13,12)].enumerated() {
            let t = Double(i+1)
            _ = rt.frame(at: t)
            rt.pointerDown(at: Vec2(4,12), at: t+0.01)
            #expect(rt.selectedText() == nil && !rt.selectionState.isDraggingSelection)
            rt.pointerMove(to: p, at: t+0.02)
            #expect(rt.selectedText() == nil && !rt.selectionState.isDraggingSelection)
            rt.pointerUp(at: i == 2 ? Vec2(4,12) : p, at: t+0.03)
            #expect(rt.state.presses == i+1)
        }
        _ = rt.frame(at: 4)
        rt.pointerDown(at: Vec2(4,12), at: 4.01)
        rt.pointerMove(to: Vec2(12,12), at: 4.02)
        #expect(rt.selectedText() == nil)
        rt.pointerMove(to: Vec2(44,12), at: 4.03)
        #expect(rt.selectedText() == baseline)
        rt.pointerUp(at: Vec2(44,12), at: 4.04)
        #expect(rt.state.presses == 3)
    }

    @Test func memoRebuildUpdatesTheThresholdWithoutChangingGeometry() {
        let rt = Runtime(state: State(), viewport: Vec2(120,60), pixelScale: 1) { state, _ in
            memo("threshold", deps: state.slop.bitPattern) {
                el().key("pad").size(120,60).clickSlop(state.slop)
                    .onClick { $0.presses += 1 }.onDrag { _, _, _ in }
            }
        }
        func slip(_ time: Double) {
            _ = rt.frame(at: time)
            rt.pointerDown(at: Vec2(20,20), at: time + 0.01)
            rt.pointerMove(to: Vec2(26,20), at: time + 0.02)
            rt.pointerUp(at: Vec2(26,20), at: time + 0.03)
        }
        slip(0)
        #expect(rt.state.presses == 0)
        rt.update(at: 0.04) { s, _ in s.slop = 12 }
        slip(0.05)
        #expect(rt.state.presses == 1)
    }

    @Test func sourceAndButtonSeparateMultiPressCounts() {
        let rt = Runtime(state: State(), viewport: Vec2(300,200), pixelScale: 1) { _, _ in
            el().size(300,200).key("pad").pointerButtons([.middle, .secondary])
                .onDrag { (s: inout State, d: Drag, _: inout Tx) in
                    if d.phase == .down { s.clicks.append(d.clicks) }
                }.onDoubleClick { s, tx in s.doubles.append(tx.touchTap()) }
        }
        _ = rt.frame(at: 0)
        func tap(_ id: UInt64, _ down: Vec2, _ up: Vec2, _ t: Double) {
            rt.touch(id: id, phase: .started, at: down, time: t)
            rt.touch(id: id, phase: .ended, at: up, time: t+0.02)
        }
        tap(1, Vec2(50,60), Vec2(56,60), 0)
        tap(2, Vec2(70,60), Vec2(75,60), 0.1)
        tap(3, Vec2(90,60), Vec2(90,60), 0.2)
        tap(4, Vec2(120,90), Vec2(120,90), 0.3)
        #expect(rt.state.clicks == [1, 2, 3, 1])
        #expect(rt.state.doubles == [true])
        for (i, button) in [PointerButton.primary, .middle, .middle, .secondary, .secondary, .primary].enumerated() {
            let t = 0.4 + Double(i) * 0.05
            rt.pointerDown(at: Vec2(120,90), button: button, at: t)
            rt.pointerUp(at: Vec2(120,90), button: button, at: t+0.02)
        }
        #expect(rt.state.clicks.suffix(6) == [1, 1, 2, 1, 2, 1])
    }

    @Test func ordinaryHeldTapsRemainEligibleWithoutAnAction() {
        let rt = Runtime(state: State(), viewport: Vec2(120,60), pixelScale: 1) { _, _ in
            el().key("tap").size(120,60).onClick { $0.presses += 1 }
        }
        _ = rt.frame(at: 0)
        for i in 0..<2 {
            let id = UInt64(i+1)
            let time = Double(i)
            let at = Vec2(60,30)
            rt.touch(id: id, phase: .started, at: at, time: time)
            _ = rt.frame(at: time+0.75)
            rt.touch(id: id, phase: .ended, at: at, time: time+0.8)
            _ = rt.frame(at: time+0.82)
            #expect(rt.state.presses == i+1)
        }
    }
}
