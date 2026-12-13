import Testing
@testable import Rune
import RuneMotion

@Suite("Hidden group motion on mount")
struct GroupMotionMountTests {
    private static func toolbar(
        reduced: Bool = false, placeholder: Bool = false, fade: Bool = false,
        groupRest: Float = 0, nestedRest: Float = 1
    ) -> Runtime<Bool> {
        Runtime(state: false, viewport: Vec2(200, 100)) { show, cx in
            cx.reducedMotion(reduced)
            var root: El<Bool> = row().key("row").size(200, 40).bg(.black).hoverGroup()
                .child(el().key("body").size(80, 20).bg(.white))
            if show {
                let motion = fade ? Anim<Float>(curve: .tween(duration: 0.2, easing: .linear)) : .instant
                var button: El<Bool> = el().key("btn").size(20, 20).bg(.white).transition(.opacity)
                if nestedRest != 1 {
                    // A delayed transition is independent of an ancestor's ordinary fade.
                    let delay = Anim<Float>(curve: .tween(duration: 0.2, easing: .linear), delay: 0.1)
                    button = button.transitionMotion(delay, delay)
                }
                let nested = nestedRest == 1 ? button
                    : row().key("nested").size(20, 20).groupOpacity(nestedRest, 1).child(button)
                var actions: El<Bool> = row().key("toolbar").size(60, 24).groupOpacity(groupRest, 1)
                    .groupMotion(motion, motion).child(nested)
                if !fade { actions = actions.opacityMotion(Anim<Float>.instant) }
                root = root.child(actions)
            } else if placeholder {
                root = root.child(row().key("streaming").size(60, 24).child(el().key("dot").size(20, 20).bg(.white)))
            }
            return col().size(200, 100).child(root)
        }
    }

    private static func check(_ rt: Runtime<Bool>, opacity: Float, tolerance: Float = 0) throws {
        let elements = rt.elements()
        for name in ["toolbar", "btn"] {
            let value = try #require(elements.first { $0.key == name }?.opacity)
            #expect(abs(value - opacity) <= tolerance, "\(name) expected \(opacity), saw \(value)")
        }
    }

    @Test(arguments: [false, true])
    func instantRevealOnNextFrameSameFrameOrReplacement(reduced: Bool) throws {
        enum Timing { case next, same, replacing }
        for timing: Timing in [.next, .same, .replacing] {
            let rt = Self.toolbar(reduced: reduced, placeholder: timing == .replacing)
            rt.frame(at: 0)
            if timing == .replacing {
                rt.pointerMove(to: Vec2(40, 20), at: 0)
                rt.frame(at: 1.0 / 60)
            }
            rt.update(at: rt.currentTime) { show, _ in show = true }
            if timing == .next {
                rt.frame(at: rt.currentTime)
                try Self.check(rt, opacity: 0)
                #expect(!rt.isAnimating)
            }
            if timing != .replacing { rt.pointerMove(to: Vec2(40, 20), at: rt.currentTime) }
            rt.frame(at: rt.currentTime)
            try Self.check(rt, opacity: 1)
            rt.frame(at: rt.currentTime + 1.0 / 60)
            try Self.check(rt, opacity: 1)
        }
    }

    @Test func nonInstantRevealUsesOnlyItsOwnCurve() throws {
        let rt = Self.toolbar(fade: true)
        rt.frame(at: 0)
        rt.update(at: 0) { show, _ in show = true }
        rt.frame(at: 0)
        try Self.check(rt, opacity: 0)
        #expect(!rt.isAnimating)
        rt.pointerMove(to: Vec2(40, 20), at: 0)
        rt.frame(at: 0)
        try Self.check(rt, opacity: 0, tolerance: 0.0001)
        rt.frame(at: 0.1)
        try Self.check(rt, opacity: 0.5, tolerance: 0.02)
        rt.frame(at: 0.25)
        try Self.check(rt, opacity: 1, tolerance: 0.001)
        #expect(!rt.isAnimating)
    }

    @Test func groupVisibilityUsesEffectiveRestAlphaAndStrictCutoff() throws {
        for (alpha, hidden) in [(Float(1.0 / 64), true), (1.0 / 32, false)] {
            let rt = Self.toolbar(groupRest: 1.0 / 16, nestedRest: alpha)
            rt.frame(at: 0)
            rt.update(at: 0) { show, _ in show = true }
            rt.frame(at: 0)
            let btn = try #require(rt.flatNodes.first { $0.key == "btn" }?.nodeId)
            #expect((rt.scene.phase(btn) == .entering) == !hidden)
        }
    }
}
