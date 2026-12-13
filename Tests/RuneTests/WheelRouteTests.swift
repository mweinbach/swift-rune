import Testing
@testable import Rune

@Suite
struct WheelRouteTests {
    private struct State {
        var target = "area/transcript"
        var forward = true
        var take = false
        var live = false
        var mounted = true
        var calls = 0
        var outer = 0
        var release = false
        var passed = true
        var log: [String] = []
    }

    private func feed(height: Float = 1000, horizontal: Bool = false) -> Runtime<State> {
        let rt = Runtime<State>(state: State(), viewport: Vec2(300, 200)) { state, _ in
            let rail: El<State> = col().key("rail").size(60, 200).scrollY(stickBottom: false)
                .child(el().key("link").size(60, 1000).shrink(0)
                    .onWheel { state, _, tx in
                        state.calls += 1
                        guard state.forward else { return true }
                        tx.forwardWheelTo(state.target)
                        if state.live { tx.liveOnly() }
                        return state.take
                    })
            var area: El<State> = row().key("area").size(300, 200).shrink(0).child(rail)
            if state.mounted {
                let transcript: El<State> = col().key("transcript").size(240, 200)
                area = area.child(horizontal
                    ? transcript.scrollX().child(el().size(height, 200).shrink(0))
                    : transcript.scrollY(stickBottom: false).child(el().size(240, height).shrink(0)))
            }
            return col().key("page").size(300, 200).scrollY(stickBottom: false)
                .child(area).child(el().size(300, 400).shrink(0))
                .onWheel { state, _, _ in state.outer += 1; return false }
        }
        rt.setWheelGlide(false)
        rt.setTrackpadMomentum(false)
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func redirectsSubsequentDeltasPastVerticalSlopAndChainsAtEnd() {
        let rt = feed()
        let count = rt.commitCount
        rt.wheelXY(30, 40, 0, -30, now: 0.01)
        _ = rt.frame(at: 0.02)
        rt.wheelXY(30, 150, 0, -25, now: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.calls == 1)
        #expect(rt.state.outer == 0)
        #expect(rt.scrollOffset(forKey: "transcript").y == 55)
        #expect(rt.scrollOffset(forKey: "rail").y == 0)
        #expect(rt.commitCount == count)
        rt.state.forward = false
        rt.wheelXY(30, 150, 0, -15, now: 0.2)
        #expect(rt.state.calls == 2)
        let short = feed(height: 100)
        short.wheelXY(30, 100, 0, -45, now: 0.01)
        _ = short.frame(at: 0.02)
        #expect(short.scrollOffset(forKey: "page").y == 45)
        #expect(short.scrollOffset(forKey: "rail").y == 0)
    }

    @Test func missingTargetDoesNotLatchOrBubbleAndHandlerControlsCommit() {
        let rt = feed()
        rt.state.target = "invalid"
        rt.wheelXY(30, 100, 0, -35, now: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(rt.state.calls == 1)
        #expect(rt.state.outer == 0)
        #expect(rt.scrollOffset(forKey: "rail").y == 0)
        #expect(rt.scrollOffset(forKey: "transcript").y == 0)
        rt.state.target = "area/transcript"
        rt.wheelXY(30, 100, 0, -20, now: 0.03)
        _ = rt.frame(at: 0.04)
        #expect(rt.state.calls == 2)
        #expect(rt.scrollOffset(forKey: "transcript").y == 20)
        let before = rt.commitCount
        rt.state.take = true
        rt.wheelXY(30, 100, 0, -20, now: 0.2)
        _ = rt.frame(at: 0.21)
        #expect(rt.commitCount > before)
        let after = rt.commitCount
        rt.state.live = true
        rt.wheelXY(30, 100, 0, -20, now: 0.4)
        _ = rt.frame(at: 0.41)
        #expect(rt.commitCount == after)
        #expect(rt.scrollOffset(forKey: "transcript").y == 60)
    }

    @Test func zeroBeginTransfersTrackpadAndMomentumAndStopsOnUnmount() {
        let rt = feed()
        rt.wheelEvent(WheelEvent(phase: .began).at(30, 100), now: 0.01)
        rt.wheelEvent(WheelEvent(dy: -30).at(30, 100), now: 0.02)
        rt.wheelEvent(WheelEvent(phase: .ended).at(30, 100), now: 0.03)
        rt.wheelEvent(WheelEvent(dy: -10, phase: .began, momentum: true).at(30, 180), now: 0.04)
        _ = rt.frame(at: 0.05)
        #expect(rt.state.calls == 1)
        #expect(rt.scrollOffset(forKey: "transcript").y == 40)
        rt.update { state, tx in state.mounted = false; tx.instant() }
        _ = rt.frame(at: 0.06)
        rt.wheelEvent(WheelEvent(dy: -15).at(30, 100), now: 0.07)
        #expect(rt.scrollOffset(forKey: "rail").y == 0)
        #expect(rt.scrollOffset(forKey: "page").y == 0)
    }

    @Test func horizontalAndSynthesizedTrackpadChooseTheForwardedPane() {
        let horizontal = feed(horizontal: true)
        horizontal.wheelXY(30, 100, -45, 0, now: 0.01)
        #expect(horizontal.scrollOffset(forKey: "transcript").x == 45)
        let rt = feed(height: 3000)
        rt.setTrackpadMomentum(true)
        rt.wheelEvent(WheelEvent(phase: .began).at(30, 100), now: 0.01)
        for i in 2...4 {
            let t = Double(i) * 0.016
            rt.wheelEvent(WheelEvent(dy: -30).at(30, 100), now: t)
            _ = rt.frame(at: t)
        }
        let lift = rt.scrollOffset(forKey: "transcript").y
        #expect(lift >= 89)
        rt.wheelEvent(WheelEvent(phase: .ended).at(30, 100), now: 0.08)
        _ = rt.frame(at: 0.096)
        #expect(rt.scrollOffset(forKey: "transcript").y > lift)
        #expect(rt.scrollOffset(forKey: "rail").y == 0)
    }

    @Test func nearestSelectorScopeOwnsTheScroll() {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(300, 200)) { _, _ in
            func pane(_ key: String) -> El<Int> {
                row().key(key).size(150, 200)
                    .child(el().size(30, 200).onWheel { _, _, tx in
                        tx.forwardWheelTo("list")
                        return false
                    })
                    .child(col().key("list").size(120, 200).scrollY(stickBottom: false)
                        .child(el().size(120, 900).shrink(0)))
            }
            return row().wFull().hFull().child(pane("left")).child(pane("right"))
        }
        _ = rt.frame(at: 0)
        rt.wheelXY(165, 100, 0, -35, now: 0.01)
        #expect(rt.scrollOffset(forKey: "left/list").y == 0)
        #expect(rt.scrollOffset(forKey: "right/list").y == 35)
    }

    @Test func releaseRepicksLiveHitWithoutReenteringAnyHandler() {
        let rt = Runtime<State>(state: State(), viewport: Vec2(300, 200)) { _, _ in
            let rail: El<State> = el().size(60, 200).onWheel { state, _, tx in
                state.log.append("rail")
                if state.release { tx.releaseWheelOwner() }
                return true
            }
            let list: El<State> = col().key("list").size(240, 200).scrollY(stickBottom: false)
                .child(el().size(240, 1000).shrink(0).onWheel { state, _, tx in
                    state.log.append("release")
                    tx.releaseWheelOwner()
                    return false
                })
            return row().size(300, 200).child(rail).child(list).onWheel { state, _, _ in
                state.log.append("outer")
                return false
            }
        }
        _ = rt.frame(at: 0)
        rt.wheelEvent(WheelEvent(phase: .began).at(30, 100), now: 0.01)
        rt.state.release = true
        rt.wheelEvent(WheelEvent(dy: -35).at(100, 100), now: 0.02)
        #expect(rt.state.log == ["rail", "rail", "release", "outer"])
        #expect(rt.scrollOffset(forKey: "list").y == 35)
        rt.wheelEvent(WheelEvent(dy: -10).at(100, 100), now: 0.03)
        #expect(rt.state.log.count == 4)
        #expect(rt.scrollOffset(forKey: "list").y == 45)
    }

    @Test func stackedLayersPassGesturesAndKeepButtonHits() {
        let rt = Runtime<State>(state: State(), viewport: Vec2(300, 200)) { state, _ in
            let canvas: El<State> = el().key("canvas").size(300, 200)
                .onWheel { state, _, _ in state.log.append("wheel"); return true }
                .onRotate { state, _, _ in state.log.append("rotate"); return true }
                .onMagnify { state, _, _ in state.log.append("magnify"); return true }
            let scrim: El<State> = el().key("overlay").absolute(x: 0, y: 0).size(300, 200)
                .onClick { state in state.log.append("click") }
                .wheelPassesBelow(state.passed)
            return col().size(300, 200).child(canvas).child(scrim).child(scrim.key("second"))
        }
        _ = rt.frame(at: 0)
        let pt = Vec2(100, 60)
        rt.wheelXY(pt.x, pt.y, 0, -30, now: 0.01)
        #expect(rt.rotate(RotateEvent(degrees: 3), at: pt, now: 0.02))
        #expect(rt.magnify(MagnifyEvent(delta: 1), at: pt, now: 0.03))
        rt.pointerDown(at: pt, at: 0.04)
        rt.pointerUp(at: pt, at: 0.05)
        _ = rt.frame(at: 0.06)
        #expect(rt.state.log == ["wheel", "rotate", "magnify", "click"])
        rt.update { state, tx in state.passed = false; tx.instant() }
        _ = rt.frame(at: 0.2)
        rt.wheelXY(pt.x, pt.y, 0, -30, now: 0.3)
        #expect(rt.state.log.count == 4)
    }
}
