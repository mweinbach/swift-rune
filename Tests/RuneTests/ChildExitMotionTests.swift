import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Parent-authored exit motion")
struct ChildExitMotionTests {
    private enum Mode: CaseIterable { case inherited, override, motionFirst, timingOnly, instant, opacityOnly, spring }

    private func runtime(_ mode: Mode, offset: Float) -> Runtime<Bool> {
        Runtime(state: true, viewport: Vec2(200, 100), pixelScale: 1) { visible, _ in
            var parent: El<Bool> = col().key("parent").sizeFull()
            if visible {
                var item: El<Bool> = el().key("item").size(40, 40).bg(.white).transition(.offset(x: 20))
                if mode != .spring {
                    let exit: Anim<Float> = mode == .inherited
                        ? .tween(duration: 0.14, easing: .easeOut) : Anim(curve: .linear(0.9))
                    item = item.transitionMotion(Anim<Float>.instant, exit)
                }
                return parent.child(item)
            }
            let transition: Transition = .offset(x: offset)
            let motion = Anim<Float>(curve: .linear(0.14))
            switch mode {
            case .motionFirst: parent = parent.childExitMotion(motion).childExit(transition)
            case .override: parent = parent.childExit(transition).childExitMotion(motion)
            case .inherited, .spring: parent = parent.childExit(transition)
            case .timingOnly: parent = parent.childExitMotion(motion)
            case .instant: parent = parent.childExit(transition).childExitMotion(Anim<Float>.instant)
            case .opacityOnly: parent = parent.childExit(transition).childExitOpacityMotion(motion)
            }
            return parent
        }
    }

    @Test func transitionTimingAndDirectionAreIndependentlyOverridable() throws {
        for mode in [Mode.inherited, .override, .motionFirst, .timingOnly, .opacityOnly] {
            for direction: Float in [-24, 24] {
                let rt = runtime(mode, offset: direction)
                _ = rt.frame(at: 0)
                _ = rt.frame(at: 1)
                rt.update { visible, tx in visible = false; tx.animated() }
                _ = rt.frame(at: 1)
                #expect(rt.elements().first(where: { $0.key == "item" })?.exiting == true)
                _ = rt.frame(at: 1.07)
                let midpoint = try #require(rt.presented("item"))
                let eased: Float = mode == .inherited ? CubicBezier.EASE_OUT.evalWithSlope(0.5).0 : 0.5
                let translation: Float = mode == .timingOnly ? 20 : direction
                let fraction: Float = mode == .opacityOnly ? 0.07 / 0.9 : eased
                #expect(abs(midpoint.opacity - (1 - eased)) < 0.001, "opacity at 70 ms for \(mode)")
                #expect(abs(midpoint.rect[0] - translation * fraction) < 0.6, "position at 70 ms for \(mode)")
                if mode != .opacityOnly {
                    _ = rt.frame(at: 1.141)
                    #expect(rt.presented("item") == nil, "unmount at tween end for \(mode)")
                }
            }
        }
    }

    @Test func instantAndDefaultSpringLifetimesRemainDistinct() {
        for mode in [Mode.instant, .spring] {
            let rt = runtime(mode, offset: -24)
            _ = rt.frame(at: 0)
            _ = rt.frame(at: 1)
            rt.update { visible, tx in visible = false; tx.animated() }
            _ = rt.frame(at: 1)
            _ = rt.frame(at: 1.001)
            if mode == .instant { #expect(rt.presented("item") == nil) }
            _ = rt.frame(at: 1.14)
            #expect((rt.presented("item") != nil) == (mode == .spring))
            _ = rt.frame(at: 2)
            #expect(rt.presented("item") == nil)
        }
    }

    @Test func parentOverrideDoesNotRestartAnAlreadyExitingChild() throws {
        let rt = Runtime(state: 0, viewport: Vec2(200, 100), pixelScale: 1) { mode, _ in
            let parent: El<Int> = memo("container", deps: 0) { col().key("parent").sizeFull() }
            if mode == 0 { return parent.child(el().key("item").size(30, 24).bg(.white).transition(.opacity)) }
            return parent.childExit(.offset(x: mode == 1 ? 40 : -40))
                .childExitMotion(Anim<Float>(curve: .linear(mode == 1 ? 0.2 : 1.4)))
        }
        _ = rt.frame(at: 0)
        rt.update { mode, _ in mode = 1 }
        _ = rt.frame(at: 0.05)
        rt.update { mode, _ in mode = 2 }
        _ = rt.frame(at: 0.1)
        let half = try #require(rt.presented("item"))
        #expect(abs(half.opacity - 0.5) < 0.001)
        #expect(abs(half.rect[0] - 20) < 0.6)
        _ = rt.frame(at: 0.21)
        #expect(rt.presented("item") == nil)
    }
}
