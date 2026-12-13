import RuneMotion
import Testing
@testable import Rune

@Suite("Per-element timing overrides")
struct ElementTimingOverrideTests {
    private func tick<Value>(_ rt: Runtime<Value>, at time: Double, native: Bool) {
        if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
    }

    enum Plan: CaseIterable { case authored, transaction, instant, reduced }

    @Test(arguments: Plan.allCases, [false, true])
    func parentFrameMotionDoesNotOverrideTheChildCommit(_ plan: Plan, _ native: Bool) throws {
        let rt = Runtime(state: Float(100), viewport: Vec2(400, 200)) { width, _ in
            let child: El<Float> = el().key("child").size(width * 0.5, 20)
            let parent: El<Float> = col().key("parent").size(width, 60).widthLeads().child(child)
            let timing: Anim<Float> = plan == .transaction ? .instant : Anim(curve: .linear(0.4))
            return col().sizeFull().child(parent.frameMotion(timing))
        }
        if plan == .reduced { rt.setSystemReducedMotion(true) }
        tick(rt, at: 0, native: native)
        rt.update(at: 0) { width, tx in
            width = 200
            switch plan {
            case .authored: tx.motion(Spring(duration: 0.05, bounce: 0))
            case .transaction: tx.motionCurve(.linear(0.4))
            case .instant: tx.instant()
            case .reduced: break
            }
        }
        if plan == .transaction || plan == .authored { tick(rt, at: 0, native: native) }
        let time = plan == .transaction ? 0.1 : (plan == .authored ? 0.2 : 1.0 / 120)
        tick(rt, at: time, native: native)
        let parent = try #require(rt.element(byKey: "parent")).rect[2]
        let child = try #require(rt.element(byKey: "child")).rect[2]
        if plan == .authored {
            #expect(abs(parent - 150) < 2)
            tick(rt, at: 0.45, native: native)
            let landed = try #require(rt.element(byKey: "parent")).rect[2]
            #expect(abs(landed - 200) < 0.1)
        } else {
            #expect(abs(parent - 200) < 0.1)
        }
        if plan == .transaction { #expect(abs(child - 62.5) < 3) }
        else { #expect(abs(child - 100) < 0.5) }
    }

    @Test(arguments: [false, true])
    func transitionEnterAndExitHaveIndependentClocks(_ native: Bool) throws {
        func view(_ shown: Bool, _: inout Cx<Bool>) -> El<Bool> {
            let page: El<Bool> = col().sizeFull()
            guard shown else { return page }
            return page.child(el().key("toast").size(100, 40).bg(.white).transition(.opacity)
                .transitionMotion(Anim<Float>(curve: .linear(0.4)), Anim<Float>(curve: .linear(0.2))))
        }
        let rt = Runtime(state: false, viewport: Vec2(200, 100), view: view)
        func opacity(_ t: Double) -> Float? {
            tick(rt, at: t, native: native)
            return rt.elements().first { $0.key == "toast" }?.opacity
        }
        #expect(opacity(0) == nil)
        rt.update(at: 0) { shown, _ in shown = true }
        _ = opacity(0)
        let enter = try #require(opacity(0.2))
        #expect(abs(enter - 0.5) < 0.08)
        #expect(opacity(0.45) == 1)
        rt.update(at: 0.45) { shown, _ in shown = false }
        _ = opacity(0.45)
        let exit = try #require(opacity(0.55))
        #expect(abs(exit - 0.5) < 0.08)
        #expect(opacity(0.7) == nil)
        rt.update(at: 0.7) { shown, tx in shown = true; tx.instant() }
        #expect(opacity(0.71) == 1)
        rt.update(at: 0.71) { shown, tx in shown = false; tx.instant() }
        #expect(opacity(0.72) == nil)

        let reduced = Runtime(state: false, viewport: Vec2(200, 100), view: view)
        reduced.setSystemReducedMotion(true)
        tick(reduced, at: 0, native: native)
        reduced.update(at: 0) { shown, _ in shown = true }
        tick(reduced, at: 0, native: native)
        tick(reduced, at: 0.22, native: native)
        let toast = try #require(reduced.element(byKey: "toast"))
        #expect(abs(toast.opacity - 1) < 0.001)
    }

    @Test(arguments: Plan.allCases, [false, true])
    func matchingFollowsAuthoredOrCommitCurveUnlessCut(_ plan: Plan, _ native: Bool) throws {
        let rt = Runtime(state: false, viewport: Vec2(240, 60)) { right, _ in
            var pill: El<Bool> = el().key(right ? "pill-b" : "pill-a").matched("pill")
                .size(40, 40).bg(right ? .white : .black)
            if plan != .transaction { pill = pill.matchedMotion(Anim<Float>(curve: .linear(0.4))) }
            let fill: El<Bool> = el().size(200, 40)
            return row().sizeFull().children(right ? [fill, pill] : [pill, fill])
        }
        if plan == .reduced { rt.setSystemReducedMotion(true) }
        tick(rt, at: 0, native: native)
        rt.update(at: 0) { right, tx in
            right = true
            switch plan {
            case .authored: tx.motion(Spring(duration: 0.05, bounce: 0))
            case .transaction: tx.motionCurve(.linear(0.4))
            case .instant: tx.instant()
            case .reduced: break
            }
        }
        if plan == .authored || plan == .transaction {
            tick(rt, at: 0, native: native)
            tick(rt, at: 0.2, native: native)
            let middle = try #require(rt.element(byKey: "pill-b")).rect[0]
            #expect(abs(middle - 100) < 5)
            tick(rt, at: 0.45, native: native)
        } else {
            tick(rt, at: plan == .instant ? 1.0 / 120 : 0.05, native: native)
        }
        let end = try #require(rt.element(byKey: "pill-b")).rect[0]
        #expect(abs(end - 200) < 0.5)
    }

    @Test(arguments: [false, true])
    func memoRootRereadsTimingAfterACacheHit(_ native: Bool) throws {
        let rt = Runtime(state: false, viewport: Vec2(300, 100)) { fast, _ in
            let card: El<Bool> = memo("card", deps: 0) { el().h(40).bg(.white) }
            let timing: Anim<Float> = fast ? .instant : Anim(curve: .linear(0.4))
            return col().sizeFull().child(card.w(fast ? 200 : 100).frameMotion(timing))
        }
        tick(rt, at: 0, native: native)
        rt.update(at: 0) { fast, tx in
            fast = true
            tx.motionCurve(.linear(0.4))
        }
        tick(rt, at: 1.0 / 120, native: native)
        let width = try #require(rt.element(byKey: "card")).rect[2]
        #expect(abs(width - 200) < 0.1)
    }
}
