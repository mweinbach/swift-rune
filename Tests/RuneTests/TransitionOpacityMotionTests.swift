// crates/rune/src/runtime/motion/transition_opacity_motion_tests.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Separate timing for transitions and opacity")
struct TransitionOpacityMotionTests {
    private func item(_ rt: Runtime<Bool>, _ t: Double, _ native: Bool) -> ElementInfo? {
        if native { _ = rt.renderFrame(at: t) } else { _ = rt.frame(at: t) }
        return rt.elements().first { $0.key == "item" }
    }

    @Test(arguments: [false, true])
    func opacityAndBlurFinishWhileScaleIsStillSpringing(native: Bool) throws {
        let spatial = Spring.fromOmegaZeta(omega: Float(380).squareRoot(), zeta: 0.8)
        let transition = Transition.blurReplace().springs(SpringPair(enter: spatial, exit: spatial))
        let rt = Runtime(state: false, viewport: Vec2(200, 120), pixelScale: 1) { shown, _ in
            let page: El<Bool> = col().sizeFull()
            guard shown else { return page }
            return page.child(el().key("item").size(100, 60).bg(.white).transition(transition)
                .transitionOpacityMotion(Anim<Float>.tween(duration: 0.1, easing: .easeOut),
                                         Anim<Float>(curve: .linear(0.1))))
        }
        _ = item(rt, 0, native)
        rt.update(at: 0) { $0 = true; $1.animated() }
        _ = item(rt, 0, native)
        let entering = try #require(item(rt, 0.05, native))
        let expected = CubicBezier.EASE_OUT.evalWithSlope(0.5).0
        #expect(abs(entering.opacity - expected) < 0.02)
        #expect(entering.scale < 0.98)
        let fxDone = try #require(item(rt, 0.105, native))
        #expect(abs(fxDone.opacity - 1) < 0.001 && fxDone.blur < 0.001)
        #expect(fxDone.scale < 0.995)
        let rest = try #require(item(rt, 1.605, native))
        #expect(abs(rest.scale - 1) < 0.0001 && abs(rest.opacity - 1) < 0.0001)
        rt.update(at: 1.605) { $0 = false; $1.animated() }
        _ = item(rt, 1.605, native)
        let exiting = try #require(item(rt, 1.655, native))
        #expect(exiting.exiting)
        #expect(abs(exiting.opacity - 0.5) < 0.02)
        #expect(exiting.scale > 0.98)
        #expect(item(rt, 1.715, native) == nil)
    }

    @Test(arguments: [false, true])
    func aSlowFadeKeepsTheChildAfterTravelCompletes(native: Bool) throws {
        let rt = Runtime(state: true, viewport: Vec2(200, 100), pixelScale: 1) { shown, _ in
            let page: El<Bool> = col().sizeFull()
            guard shown else { return page }
            return page.child(el().key("item").size(60, 40).bg(.white)
                .transition(Transition.offset(x: 30).combined(with: .opacity))
                .transitionMotion(Anim<Float>.instant, Anim<Float>(curve: .linear(0.08)))
                .transitionOpacityMotion(Anim<Float>.instant, Anim<Float>(curve: .linear(0.32))))
        }
        _ = item(rt, 0, native)
        rt.update(at: 0) { $0 = false; $1.animated() }
        _ = item(rt, 0, native)
        let mid = try #require(item(rt, 0.10, native))
        #expect(mid.exiting)
        #expect(abs(mid.rect[0] - 30) < 0.5)
        #expect(abs(mid.opacity - (1 - 0.10 / 0.32)) < 0.02)
        #expect(item(rt, 0.34, native) == nil)
    }

    @Test(arguments: [false, true])
    func parentCanOverrideBothLanesIndependentlyOfModifierOrder(native: Bool) throws {
        enum Mode { case normal, reduced, instant }
        for mode in [Mode.normal, .reduced, .instant] {
            for opacityFirst in [false, true] {
                let rt = Runtime(state: true, viewport: Vec2(200, 100), pixelScale: 1) { shown, _ in
                    let parent: El<Bool> = col().key("parent").sizeFull()
                    if shown {
                        return parent.child(el().key("item").size(40, 40).bg(.white)
                            .transition(.offset(x: 24))
                            .transitionOpacityMotion(Anim<Float>.instant, Anim<Float>(curve: .linear(0.9))))
                    }
                    let transition = Transition.offset(x: -24)
                    let spatial = Anim<Float>(curve: .linear(0.08))
                    let fade = Anim<Float>(curve: .linear(0.24))
                    return opacityFirst
                        ? parent.childExitOpacityMotion(fade).childExitMotion(spatial).childExit(transition)
                        : parent.childExit(transition).childExitMotion(spatial).childExitOpacityMotion(fade)
                }
                if mode == .reduced { rt.setSystemReducedMotion(true) }
                _ = item(rt, 0, native)
                rt.update(at: 0) { shown, tx in
                    shown = false
                    if mode == .instant { tx.instant() } else { tx.animated() }
                }
                if mode == .instant {
                    #expect(item(rt, 1.0 / 120, native) == nil)
                    continue
                }
                _ = item(rt, 0, native)
                let mid = try #require(item(rt, mode == .normal ? 0.12 : 0.09, native))
                #expect(mid.exiting)
                if mode == .reduced {
                    #expect(abs(mid.rect[0]) < 0.0001)
                    #expect(item(rt, 0.2, native) == nil)
                } else {
                    #expect(abs(mid.rect[0] + 24) < 0.5)
                    #expect(abs(mid.opacity - 0.5) < 0.02)
                    #expect(item(rt, 0.25, native) == nil)
                }
            }
        }
    }

    #if DEBUG
    @Test func memoReuseIncludesParentAndChildTransitionTiming() {
        let fast = Anim<Float>(curve: .linear(0.1)), slow = Anim<Float>(curve: .linear(0.4))
        let base: El<Void> = col().childExit(.scale(0.9))
        let a = base.childExitOpacityMotion(fast)
        let b = base.childExitOpacityMotion(fast)
        #expect(MemoDifference.first(a, b, state: ()) == nil)
        #expect(MemoDifference.first(a, base, state: ())?.kind == "visuals")
        #expect(MemoDifference.first(a, base.childExitOpacityMotion(slow), state: ())?.kind == "visuals")
        #expect(MemoDifference.first(a, b.childExit(.scale(0.8)), state: ())?.kind == "visuals")
        let both = a.transitionOpacityMotion(fast, slow)
        #expect(MemoDifference.first(both, b.transitionOpacityMotion(fast, slow), state: ()) == nil)
        #expect(MemoDifference.first(both, b.transitionOpacityMotion(slow, fast), state: ())?.kind == "visuals")
    }
    #endif
}
