import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Press tracks across a tree commit")
struct PressCarryTests {
    private enum Trigger { case steady, touch, down, pressing, poll, secondary, release, disable }
    private struct State {
        var extra = false
        var disabled = false
        var tapped = false
    }
    private let p = Vec2(50, 20)
    private let dt = 1.0 / 60

    private func make(_ trigger: Trigger, native: Bool = false) -> Runtime<State> {
        let rt = Runtime(state: State(), viewport: Vec2(240, 160), pixelScale: 1) { s, cx in
            var root: El<State> = col().size(240, 160)
            var button: El<State> = el().key("button").size(100, 40).bg(.black).disabled(s.disabled)
                .onPress { m in
                    m.tapped = true
                    if trigger == .down || trigger == .release { m.extra = true }
                }
            if trigger == .down { button = button.pressOnDown() }
            if trigger == .secondary { button = button.onSecondaryClick { _, _, _ in } }
            if trigger != .pressing || s.extra {
                button = button.press(.white).pressScale(0.95).pressOffset(2, 4)
            }
            if trigger == .pressing {
                button = button.onPressingChange { m, down, _ in if down { m.extra = true } }
                if s.extra { root = root.child(el().h(30)) }
                return root.child(col().child(button))
            }
            root = root.child(button)
            if trigger == .touch {
                return root.child(el().key(cx.hoverNone() ? "touch" : "hint").size(100, 20))
            }
            if s.extra || s.disabled { root = root.child(el().key("extra").size(100, 20)) }
            return root
        }
        paint(rt, at: 0, native: native)
        if trigger == .poll || trigger == .secondary {
            rt.poll = { s, _, _ in
                if s.extra { return false }
                s.extra = true
                return true
            }
        }
        return rt
    }

    private func paint(_ rt: Runtime<State>, at t: Double, native: Bool) {
        if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
    }

    private func sample(_ rt: Runtime<State>) throws -> (ElementInfo, Vec2) {
        let report = try #require(rt.element(byKey: "button"))
        let id = try #require(rt.flatNodes.first(where: { $0.key == "button" })?.nodeId)
        return (report, rt.pressOffsetValue(for: id))
    }

    private func down(_ rt: Runtime<State>, touch: Bool = false) {
        if touch {
            rt.touchDown(id: 1, at: p, time: 0)
        } else {
            rt.pointerMove(to: p, at: 0)
            rt.pointerDown(at: p, at: 0)
        }
    }

    @Test(arguments: [false, true])
    func touchHoverChangeMatchesSteadyMouseFromFirstFrame(native: Bool) throws {
        let rt = make(.touch, native: native)
        let mouse = make(.steady, native: native)
        let commits = rt.viewCommitCount
        down(rt, touch: true)
        down(mouse)
        for i in 1...10 {
            paint(rt, at: Double(i) * dt, native: native)
            paint(mouse, at: Double(i) * dt, native: native)
            let (info, offset) = try sample(rt)
            let (expected, expectedOffset) = try sample(mouse)
            if i == 1 {
                #expect(rt.viewCommitCount > commits)
                #expect(rt.element(byKey: "touch") != nil)
                #expect(info.rect[2] < 100 && info.press > 0)
                #expect(offset.x > 0 && offset.y > 0)
            }
            for axis in 0..<4 { #expect(abs(info.rect[axis] - expected.rect[axis]) < 0.0001) }
            #expect(abs(info.press - expected.press) < 0.0001)
            #expect(abs(offset.x - expectedOffset.x) < 0.0001)
            #expect(abs(offset.y - expectedOffset.y) < 0.0001)
        }
    }

    @Test(arguments: [false, true])
    func sameFrameMutationRetargetsCapturedAndSecondaryButtons(native: Bool) throws {
        for trigger in [Trigger.poll, .down, .pressing, .secondary] {
            let rt = make(trigger, native: native)
            let before = try sample(rt).0.path
            if trigger == .secondary {
                rt.pointerMove(to: p, at: 0)
                rt.secondaryDown(at: p, at: 0)
            } else {
                down(rt)
            }
            paint(rt, at: dt, native: native)
            let (info, offset) = try sample(rt)
            #expect(rt.state.extra)
            if trigger == .pressing { #expect(info.path != before) }
            let detail: Comment = "\(trigger) moved \(before) to \(info.path), capture \(rt.pressedPath ?? rt.secondaryCapturedPath ?? "none")"
            #expect(info.rect[2] < 100, detail)
            #expect(info.press > 0, detail)
            #expect(offset.x > 0, detail)
            #expect(offset.y > 0, detail)
        }
    }

    @Test(arguments: [false, true])
    func releaseMatchesSteadySpringOnFirstFrame(touch: Bool) throws {
        let rt = make(.release)
        let plain = make(.steady)
        for r in [rt, plain] {
            down(r, touch: touch)
            for i in 1...10 { _ = r.frame(at: Double(i) * dt) }
        }
        let (before, offset) = try sample(rt)
        for r in [rt, plain] {
            if touch { r.touchUp(id: 1, at: p, time: 10 * dt) }
            else { r.pointerUp(at: p, at: 10 * dt) }
            _ = r.frame(at: 11 * dt)
        }
        let (after, released) = try sample(rt)
        let (expected, expectedOffset) = try sample(plain)
        #expect(rt.state.tapped && rt.state.extra)
        #expect(before.rect[2] < 95.5 && before.press > 0.99)
        #expect(after.rect[2] > before.rect[2] && after.press < before.press - 0.01)
        #expect(released.x < offset.x - 0.05 && released.y < offset.y - 0.1)
        #expect(abs(after.rect[2] - expected.rect[2]) < 0.0001)
        #expect(abs(after.press - expected.press) < 0.0001)
        #expect(abs(released.x - expectedOffset.x) < 0.0001 && abs(released.y - expectedOffset.y) < 0.0001)
    }

    @Test(arguments: [false, true])
    func disablingAHeldControlStartsReleaseOnCommit(native: Bool) throws {
        let rt = make(.disable, native: native)
        down(rt)
        for i in 1...10 { paint(rt, at: Double(i) * dt, native: native) }
        let (before, offset) = try sample(rt)
        rt.update { m, _ in m.disabled = true }
        paint(rt, at: 11 * dt, native: native)
        let (after, released) = try sample(rt)
        #expect(before.rect[2] < 95.5 && before.press > 0.99)
        #expect(after.rect[2] > before.rect[2] && after.press < before.press - 0.01)
        #expect(released.x < offset.x - 0.05 && released.y < offset.y - 0.1)
        for i in 12...80 { paint(rt, at: Double(i) * dt, native: native) }
        let (rest, finalOffset) = try sample(rt)
        #expect(abs(rest.rect[2] - 100) < 0.001 && rest.press < 0.001)
        #expect(abs(finalOffset.x) + abs(finalOffset.y) < 0.001)
    }
}
