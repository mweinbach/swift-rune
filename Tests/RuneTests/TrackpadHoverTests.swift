// crates/rune/src/runtime/tests/trackpad_hover.rs
import RuneMotion
import Testing
@testable import Rune

@Suite("Hover during phased trackpad gestures")
@MainActor
struct TrackpadHoverTests {
    private func rows(_ scale: Float = 1) -> Runtime<[Int]> {
        let rt = Runtime<[Int]>(state: [], viewport: Vec2(200, 200), pixelScale: 1) { _, cx in
            cx.timeScale(scale)
            let list: El<[Int]> = col().key("rows").wFull().children((0..<200).map { i -> El<[Int]> in
                var badge: El<[Int]> = el().key("a\(i)").size(10, 10).bg(.white).groupOpacity(0, 1)
                if i % 20 == 0 { badge = badge.groupScale(1.04) }
                let item: El<[Int]> = row().key("r\(i)").wFull().h(20).hoverGroup()
                    .onHoverChange { events, inside, _ in events.append(inside ? i : -i) }.child(badge)
                return i % 20 == 1 ? item.hoverGroupShared("shared-row") : item
            })
            return col().size(200, 200).child(col().key("scroll").size(200, 200)
                .scrollY(stickBottom: false).child(list))
        }
        rt.setLiveVisible(true)
        _ = rt.renderFrame(at: 0)
        rt.pointerMove(to: Vec2(100, 110), at: 0)
        _ = rt.renderFrame(at: 1 / 120)
        _ = rt.renderFrame(at: 1 / 60)
        #expect(rt.state == [5])
        return rt
    }

    private func wheel(_ rt: Runtime<[Int]>, _ dy: Float, _ phase: GesturePhase,
                       step: Double = 1 / 60) {
        rt.wheel(WheelEvent(dx: 0, dy: dy, precise: true, phase: phase), at: rt.pointerPosition, now: rt.clock())
        _ = rt.renderFrame(at: rt.clock() + step)
    }

    @Test func oneExitAndOneEntryAcrossMomentum() throws {
        let rt = rows()
        // Swift separately indexes group, motion and scale members.
        #expect(rt.layoutObservers.hoverGroups.count == 10)
        #expect(rt.layoutObservers.interactionScales.count == 10)
        wheel(rt, -40, .began)
        for _ in 0..<8 { wheel(rt, -20, .changed) }
        #expect(rt.hoverHold.held)
        #expect(rt.state == [5, -5])
        wheel(rt, 0, .ended)
        #expect(rt.hoverHold.held)
        wheel(rt, -20, .began)
        for _ in 0..<5 { wheel(rt, -20, .changed) }
        #expect(rt.hoverHold.held)
        #expect(rt.state == [5, -5])
        wheel(rt, 0, .ended, step: 0)
        let due = try #require(rt.scrollHoldWake)
        _ = rt.renderFrame(at: due)
        _ = rt.renderFrame(at: due + 1 / 60)
        #expect(!rt.hoverHold.held)
        let offset = try #require(rt.scrollOffsets.values.first?.y)
        #expect(rt.state == [5, -5, Int((offset + 110) / 20)])
    }

    @Test func movingPointerResolvesHoverBeforeMomentumEnds() {
        let rt = rows()
        wheel(rt, -100, .began)
        #expect(rt.hoverHold.held)
        rt.pointerMove(to: Vec2(100, 112), at: rt.clock())
        _ = rt.renderFrame(at: rt.clock() + 1 / 60)
        _ = rt.renderFrame(at: rt.clock() + 1 / 60)
        #expect(!rt.hoverHold.held)
        #expect(rt.state.last == 10)
    }

    @Test(arguments: [Float(1), 0.3, 1.7])
    func fingerLiftAfterPauseArmsOneRealTimeWake(scale: Float) throws {
        let rt = rows(scale)
        wheel(rt, -60, .began, step: 0)
        _ = rt.renderFrame(at: rt.clock() + 0.14)
        #expect(rt.hoverHold.held)
        wheel(rt, 0, .ended, step: 0)
        let due = try #require(rt.inputMachines.wheelLock.phasedHoverHoldDue(at: rt.clock()))
        #expect(rt.scrollHoldWake == due)
        #expect(rt.hoverHold.held)
        _ = rt.renderFrame(at: due - 1e-9)
        #expect(!rt.inputMachines.wheelLock.phasedCarrying(at: rt.clock()))
        #expect(!rt.hoverHold.held)
        #expect(rt.scrollHoldWake == nil)
        _ = rt.renderFrame(at: rt.clock())
        #expect(rt.scrollHoldWake == nil)
    }
}
