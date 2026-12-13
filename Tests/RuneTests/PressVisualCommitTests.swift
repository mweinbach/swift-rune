import RuneMotion
@testable import Rune
import Testing

@MainActor
@Suite("Press visuals and view reads")
struct PressVisualCommitTests {
    @Test func instantPaintFollowsInsideOutsideWithoutRebuilding() throws {
        let runtime = Runtime(state: (), viewport: Vec2(200, 100), pixelScale: 1) { _, _ -> El<Void> in
            col().child(
                el().key("hold").label("Hold").preserveFocusOnPress().size(90, 50).bg(.black).press(.white).pressScale(0.9)
                    .pressMotion(.instant, .instant).onPress { _, tx in tx.liveOnly() }
            )
        }
        runtime.frame(at: 0)
        let box = try #require(runtime.element(byKey: "hold")).rect
        let inside = Vec2(box[0] + 40, box[1] + 20)
        let outside = Vec2(196, 94)
        let baseline = runtime.viewCommitCount
        runtime.pointerDown(at: inside, at: 0.01)
        #expect(!runtime.rests())
        runtime.frame(at: 0.02)
        let pressed = try #require(runtime.element(byKey: "hold"))
        #expect(pressed.press == 1)
        #expect(abs(pressed.scale - 0.9) < 0.001)
        #expect(runtime.viewCommitCount == baseline)
        runtime.pointerMove(to: outside, at: 0.03)
        runtime.frame(at: 0.04)
        let left = try #require(runtime.element(byKey: "hold"))
        #expect(left.press == 0)
        #expect(left.scale == 1)
        #expect(runtime.viewCommitCount == baseline)
        runtime.pointerMove(to: inside, at: 0.05)
        runtime.frame(at: 0.06)
        #expect(runtime.element(byKey: "hold")?.press == 1)
        runtime.pointerUp(at: inside, at: 0.07)
        runtime.frame(at: 0.08)
        #expect(runtime.element(byKey: "hold")?.press == 0)
        #expect(runtime.element(byKey: "hold")?.scale == 1)
        #expect(runtime.viewCommitCount == baseline)
    }

    @Test(arguments: [false, true])
    func explicitReadTracksPressAndRelease(inRegion: Bool) throws {
        let runtime = Runtime(state: (), viewport: Vec2(200, 100), pixelScale: 1) { _, cx -> El<Void> in
            func body() -> El<Void> {
                let pressed = inRegion ? cx.pressedKey == "button" : cx.isPressed("button")
                return el().key("button").preserveFocusOnPress().size(100, 50).label(pressed ? "down" : "up")
                    .onPress { _, tx in tx.liveOnly() }
            }
            return col().child(inRegion ? region("control", build: body) : body())
        }
        runtime.frame(at: 0)
        let box = try #require(runtime.element(byKey: "button")).rect
        let point = Vec2(box[0] + 40, box[1] + 25)
        #expect(runtime.element(byKey: "button")?.label == "up")
        runtime.pointerDown(at: point, at: 0.01)
        runtime.frame(at: 0.02)
        #expect(runtime.element(byKey: "button")?.label == "down")
        runtime.pointerUp(at: point, at: 0.03)
        runtime.frame(at: 0.04)
        #expect(runtime.element(byKey: "button")?.label == "up")
    }

    @Test func ordinaryPressStillCommitsModelEdits() throws {
        let runtime = Runtime(state: 0, viewport: Vec2(200, 100), pixelScale: 1) { count, _ -> El<Int> in
            col().child(el().key("button").preserveFocusOnPress().size(90, 50).press(.white)
                .label(String(count)).onPress { $0 += 1 })
        }
        runtime.frame(at: 0)
        let box = try #require(runtime.element(byKey: "button")).rect
        let point = Vec2(box[0] + 40, box[1] + 25)
        let baseline = runtime.viewCommitCount
        runtime.pointerDown(at: point, at: 0.01)
        runtime.frame(at: 0.02)
        #expect(runtime.viewCommitCount == baseline)
        runtime.pointerUp(at: point, at: 0.03)
        runtime.frame(at: 0.04)
        #expect(runtime.viewCommitCount == baseline + 1)
        #expect(runtime.element(byKey: "button")?.label == "1")
    }

    @Test func focusChangesRemainObservable() {
        let runtime = Runtime(state: (), viewport: Vec2(200, 100), pixelScale: 1) { _, cx -> El<Void> in
            col().child(el().key("focus").size(90, 50).role(.button).focusable().press(.white)
                .label(cx.focusedKey == "focus" ? "Focused" : "Ready").onPress { _, tx in tx.liveOnly() })
        }
        runtime.frame(at: 0)
        let baseline = runtime.viewCommitCount
        runtime.pointerDown(at: Vec2(20, 20), at: 0.01)
        runtime.frame(at: 0.02)
        #expect(runtime.viewCommitCount > baseline)
        #expect(runtime.element(byKey: "focus")?.label == "Focused")
    }
}
