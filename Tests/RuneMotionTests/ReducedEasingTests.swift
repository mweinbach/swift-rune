import Testing
@testable import RuneMotion

@Suite("Reduced-motion easing")
struct ReducedEasingTests {
    private let piecewise = Easing.piecewise([Vec2(0, 0), Vec2(0.25, 0.6), Vec2(1, 1)])
    private let spec = NodeSpec(.fromXYWH(0, 0, 40, 40))
    private let optIn = Curve.tween(duration: 0.18, easing: .easeOut).preserveReducedEasing()

    private func reduced() -> Scene {
        var scene = Scene()
        scene.setReducedMotion(true)
        _ = scene.frameAt(0)
        return scene
    }

    @Test func smoothUnitCurves() {
        let good: [Easing] = [
            .linear, .ease, .easeIn, .easeOut, .easeInOut, .enter, .exit, .drawOn,
            .cubicBezier(CubicBezier(0.16, 1, 0.3, 1)),
            .cubicBezier(CubicBezier(0.2, 1, 0.8, 0)),
            .cubicBezier(CubicBezier(0.2, 1.05, 0.4, 0.6)),
            .piecewise([]), piecewise,
            .piecewise([Vec2(0,0), Vec2(0.5,0.5), Vec2(0.5,0.5), Vec2(1,1)]),
            .piecewise([Vec2(0.2,0), Vec2(0.8,1)])
        ]
        for easing in good {
            #expect(easing.isMonotonicUnit)
            var last = easing.sample(0)
            #expect(abs(last) < 1e-6)
            for index in 1...256 {
                let value = easing.sample(Float(index) / 256)
                #expect(value >= last - 1e-5 && value <= 1.00001)
                last = value
            }
            #expect(abs(last - 1) < 1e-6)
        }
        var invalid = CubicBezier.EASE
        invalid.x1 = -0.1
        var bad: [Easing] = [
            .overshoot, .cubicBezier(invalid), .cubicBezier(CubicBezier(0.2,1.01,0.8,1)),
            .cubicBezier(CubicBezier(0.6,-0.28,0.735,0.045)), .cubicBezier(CubicBezier(0.2,0,0.4,1.2)),
            .cubicBezier(CubicBezier(0.2,1.2,0.8,0)), .cubicBezier(CubicBezier(0.2,1.5,0.8,-0.5)),
            .cubicBezier(CubicBezier(0.2,.infinity,0.5,1)), .piecewise([Vec2.zero]),
            .piecewise([.zero, Vec2(0.3,0.7), Vec2(0.6,0.5), Vec2(1,1)]),
            .piecewise([.zero, Vec2(0.5,0), Vec2(0.5,1), Vec2(1,1)]),
            .piecewise([.zero, Vec2(0.7,0.5), Vec2(0.4,0.8), Vec2(1,1)]),
            .piecewise([Vec2(0,0.2), Vec2(1,1)]), .piecewise([.zero, Vec2(1,0.8)]),
            .piecewise([Vec2(-0.2,0), Vec2(1,1)]), .piecewise([.zero, Vec2(1.2,1)])
        ]
        invalid.x1 = .nan
        bad.append(.cubicBezier(invalid))
        for step in [StepPosition.jumpStart, .jumpEnd, .jumpNone, .jumpBoth] { bad.append(.steps(4, step)) }
        for y: Float in [1.2, -0.1, .nan] { bad.append(.piecewise([.zero, Vec2(0.5,y), Vec2(1,1)])) }
        for easing in bad { #expect(!easing.isMonotonicUnit) }
    }

    @Test func curveDefaultsAndDurationCaps() {
        let base = Curve.tween(duration: 0.18, easing: .easeOut)
        let plain = Anim<Float>(curve: base)
        #expect(!plain.preservesReducedEasing && optIn.preservesReducedEasing)
        #expect(optIn.curve == base && optIn.delay == 0 && optIn.blend == .auto)
        for prop in [PropClass.opacity, .presence, .color] {
            for d: Float in [0, -0.1, .nan] {
                let c = Curve.tween(duration: d, easing: .easeOut)
                #expect(prop.forReducedMotion(c) == .instant)
                #expect(prop.reducePreservingEasing(c) == .instant)
            }
            #expect(prop.forReducedMotion(.spring(.none)) == .instant)
            #expect(prop.forReducedMotion(.spring(.smooth)) == .REDUCED_FADE)
            #expect(prop.forReducedMotion(.tween(duration: 0.08, easing: .linear)) == .easeInOut(0.08))
            for d: Float in [0.18, 0.5, .infinity] {
                let c = Curve.tween(duration: d, easing: .easeOut)
                #expect(prop.forReducedMotion(c) == .REDUCED_FADE)
                #expect(prop.reducePreservingEasing(c) == (prop == .color ? .REDUCED_FADE : base))
            }
            for unsafe in [Easing.overshoot, .steps(4,.jumpStart)] {
                #expect(prop.reducePreservingEasing(.tween(duration: 0.1, easing: unsafe)) == .easeInOut(0.1))
            }
        }
        for prop in [PropClass.spatial, .scale, .rotation, .shape, .blur] {
            #expect(prop.forReducedMotion(base) == .instant)
            #expect(prop.reducePreservingEasing(base) == .instant)
        }
        for prop in [PropClass.gesture, .other] {
            #expect(prop.forReducedMotion(base) == base)
            #expect(prop.reducePreservingEasing(base) == base)
        }
    }

    @Test func onlyOpacityQualifies() {
        var retained = TransitionEffect.opacity(0)
        retained.anchor = Vec2(0, 1)
        retained.smallScale = true
        #expect(retained.isOpacityOnly)
        #expect(TransitionEffect.opacity(0.4).isOpacityOnly)
        #expect(!TransitionEffect.identity.isOpacityOnly)
        retained.zeroOpacity = .nan
        #expect(!retained.isOpacityOnly)
        let transitions: [Transition] = [
            .scale(0.96), .offset(y: 8).combined(with: .opacity), .move(edge: .top),
            .push(from: .bottom), .roll(edge: .top), .slide, .blur(sigma: 2),
            .blurReplace(), .reveal(edge: .leading), .draw
        ]
        for transition in transitions {
            #expect(!transition.insertion.kitRules(removal: false).isOpacityOnly)
        }
    }

    @Test func entranceTimingAndPartialOpacity() throws {
        var scene = reduced()
        let ids = (1...5).map { NodeId(UInt64($0)) }
        let short = Curve.tween(duration: 0.10, easing: .easeOut).preserveReducedEasing()
        let long = Curve.tween(duration: 0.6, easing: .easeOut).preserveReducedEasing()
        let normal = Anim<Float>.tween(duration: 0.18, easing: .easeOut)
        var partial = Transition.opacity
        partial.insertion = .opacity(0.2)
        for (i, anim) in [normal, long, short, optIn, short].enumerated() {
            scene.setTransitionMotion(ids[i], enter: anim, exit: Anim<Float>.instant)
            scene.insertDelayed(ids[i], spec.transition(i == 3 ? partial : .opacity), .animated, delay: i == 4 ? 0.05 : 0)
        }
        _ = scene.frameAt(0.05)
        #expect(abs(try #require(scene.presented(ids[2])).opacity - Easing.easeOut.sample(0.5)) < 1e-3)
        #expect(try #require(scene.presented(ids[4])).opacity < 1e-4)
        _ = scene.frameAt(0.09)
        let half = Easing.easeOut.sample(0.5)
        #expect(abs(try #require(scene.presented(ids[0])).opacity - 0.5) < 1e-3)
        #expect(abs(try #require(scene.presented(ids[1])).opacity - half) < 1e-3)
        #expect(abs(try #require(scene.presented(ids[3])).opacity - (0.2 + 0.8 * half)) < 1e-3)
        _ = scene.frameAt(0.10)
        #expect(abs(try #require(scene.presented(ids[4])).opacity - half) < 1e-3)
        _ = scene.frameAt(0.181)
        for id in ids { #expect(scene.phase(id) == .present) }
    }

    @Test func spatialEntranceExitAndMatchedTravelDiscardOptIn() throws {
        var scene = reduced()
        let transitions: [Transition] = [
            .scale(0.95), .offset(y: 12).combined(with: .opacity), .blur(sigma: 2), .blurReplace(),
            .push(from: .bottom), .reveal(edge: .top).combined(with: .opacity), .draw.combined(with: .opacity)
        ]
        for (index, transition) in transitions.enumerated() {
            let id = NodeId(UInt64(index + 1))
            scene.setTransitionMotion(id, enter: optIn, exit: Anim<Float>.instant)
            scene.insert(id, spec.transition(transition), .animated)
        }
        let exit = NodeId(30)
        scene.insert(exit, spec.transition(.opacity), .initial)
        scene.setTransitionMotion(exit, enter: Anim<Float>.instant, exit: optIn)
        scene.remove(exit)
        let from = NodeId(31), to = NodeId(32)
        scene.insert(from, spec.transition(.opacity), .initial)
        scene.setTransitionMotion(to, enter: optIn, exit: Anim<Float>.instant)
        scene.insert(to, NodeSpec(.fromXYWH(100,0,40,40)).transition(.opacity), .initial)
        _ = scene.frameAt(0)
        scene.matchGeometry(from, to, LayoutAnim(x: .tween(duration: 0.3, easing: .easeOut)))
        _ = scene.frameAt(0.045)
        let expected = Easing.easeInOut.sample(0.25)
        for index in transitions.indices {
            let p = try #require(scene.presented(NodeId(UInt64(index + 1))))
            #expect(abs(p.opacity - expected) < 1e-3)
            #expect(p.transform.sx == 1 && p.transform.sy == 1 && p.blur == 0)
            #expect(p.rect == MotionRect.fromXYWH(0, 0, 40, 40))
        }
        #expect(abs(try #require(scene.presented(exit)).opacity - (1 - expected)) < 1e-3)
        #expect(abs(try #require(scene.presented(to)).opacity - expected) < 1e-3)
    }

    @Test func reviveAndReenterRespectOnlyOpacity() throws {
        var scene = reduced()
        let id = NodeId(77)
        let asymmetric = Transition.asymmetric(insertion: .opacity, removal: .offset(y: 8))
        scene.setTransitionMotion(id, enter: optIn, exit: optIn)
        scene.insert(id, spec.transition(asymmetric), .animated)
        _ = scene.frameAt(0.09)
        let half = Easing.easeOut.sample(0.5)
        #expect(abs(try #require(scene.presented(id)).opacity - half) < 1e-3)
        _ = scene.frameAt(0.20)
        scene.reenter(id)
        _ = scene.frameAt(0.29)
        #expect(abs(try #require(scene.presented(id)).opacity - half) < 1e-3)
        for spatial in [false, true] {
            var reviving = reduced()
            let node = spec.transition(spatial ? .scale(0.95) : .opacity)
            reviving.insert(id, node, .initial)
            reviving.setTransitionMotion(id, enter: optIn.merge().velocity(.zero), exit: Curve.easeInOut(0.18))
            _ = reviving.frameAt(0)
            reviving.remove(id)
            _ = reviving.frameAt(0.09)
            #expect(abs(try #require(reviving.presented(id)).opacity - 0.5) < 1e-3)
            reviving.insert(id, node, .animated)
            _ = reviving.frameAt(0.18)
            let expected: Float = 0.5 + 0.5 * (spatial ? 0.5 : half)
            #expect(abs(try #require(reviving.presented(id)).opacity - expected) < 1e-3)
        }
    }

    @Test func storePreservesOnlyMonotonicOpacity() throws {
        for easing in [Easing.linear, piecewise, .easeOut, .overshoot, .steps(5,.jumpEnd)] {
            var store = AnimationStore(pixelScale: 2, reducedMotion: true)
            let id = NodeId(11)
            let anim = Curve.tween(duration: 0.4, easing: easing).preserveReducedEasing()
            store.set(id, Props.OPACITY, 0)
            store.animate(id, Props.OPACITY, to: 1, anim: anim)
            store.tickAt(0.045)
            let expected = (easing.isMonotonicUnit ? easing : Easing.easeInOut).sample(0.25)
            #expect(abs(try #require(store.get(id, Props.OPACITY)) - expected) < 1e-3)
        }
    }
}
