import Testing
@testable import RuneMotion

@Suite("CSS reversal shortening")
struct ProportionalTweenTests {
    private let id = NodeId(64)
    private let x = Prop<Float>.custom(67, .spatial, name: "x")
    private let scale = Props.UNIFORM_SCALE
    private let linear = Curve.tweenProportional(duration: 0.1, easing: .linear)

    @Test func fullSpanAndPartialReversal() throws {
        var store = AnimationStore()
        store.set(id, scale, 1)
        let track = store.animate(id, scale, to: 0.96, anim: linear)
        #expect(abs(try #require(store.logicalEnd(track)) - 0.1) < 1e-6)
        store.tickAt(0.03)
        #expect(abs(try #require(store.get(id, scale)) - 0.988) < 1e-5)
        store.animate(id, scale, to: 1, anim: linear)
        #expect(abs(try #require(store.logicalEnd(track)) - 0.06) < 1e-5)
        #expect(abs(try #require(store.sample(id, scale)) - 0.988) < 1e-5)
        store.tickAt(0.045)
        #expect(abs(try #require(store.get(id, scale)) - 0.994) < 1e-5)
        store.tickAt(0.059)
        #expect(store.isAnimating(id, scale))
        store.tickAt(0.0601)
        #expect(!store.isAnimating(id, scale))
        #expect(store.get(id, scale) == 1)

        var partial = AnimationStore()
        partial.set(id, scale, 1.02)
        let t = partial.animate(id, scale, to: 0.96, anim: linear)
        partial.tickAt(0.05)
        partial.animate(id, scale, to: 1, anim: linear)
        #expect(abs(try #require(partial.logicalEnd(t)) - (0.05 + 0.1 / 6)) < 2e-5)
    }

    @Test func easedReturnIsContinuousAndMonotone() throws {
        for easing in [Easing.easeIn, .easeOut] {
            let t: Double = easing == .easeOut ? 0.03 : 0.095
            let anim = Curve.tweenProportional(duration: 0.1, easing: easing)
            var store = AnimationStore()
            store.set(id, scale, 1)
            let track = store.animate(id, scale, to: 0.96, anim: anim)
            store.tickAt(t)
            let factor = easing.sample(Float(t / 0.1))
            var last = 1 - Float(0.04) * factor
            #expect(abs(try #require(store.get(id, scale)) - last) < 1e-5)
            store.animate(id, scale, to: 1, anim: anim)
            let duration = 0.1 * Double(factor)
            #expect(abs(try #require(store.logicalEnd(track)) - (t + duration)) < 1e-5)
            for i in 1...30 {
                store.tickAt(t + duration * Double(i) / 30)
                let current = try #require(store.get(id, scale))
                #expect(current >= last - 1e-6 && current <= 1.000001)
                last = current
            }
            store.tickAt(t + duration + 1e-4)
            #expect(store.get(id, scale) == 1 && !store.isAnimating(id, scale))
        }
    }

    @Test func inheritedVelocitySurvivesProportionalExtension() throws {
        let ext = Curve.tween(duration: 0.1, easing: .easeInOut).proportional()
        #expect(ext.velocityRule == .inherit)
        #expect(ext.blend == .proportional)
        #expect(ext.velocity(.zero) == Curve.tweenProportional(duration: 0.1))
        var store = AnimationStore()
        store.set(id, x, 0)
        let track = store.animate(id, x, to: 100, anim: ext)
        store.setTime(0.05)
        let p = try #require(store.sample(id, x))
        let v = try #require(store.sampleVelocity(id, x))
        store.animate(id, x, to: 0, anim: ext)
        #expect(abs(try #require(store.sample(id, x)) - p) < 1e-4)
        #expect(abs(try #require(store.sampleVelocity(id, x)) - v) < 1e-2)
        #expect(abs(try #require(store.logicalEnd(track)) - 0.1) < 1e-4)
    }

    @Test func rapidReversalsUsePriorShorteningFactor() throws {
        let flips: [(Double, Float)] = [(0.03, 0), (0.04, 1), (0.07, 0), (0.08, 1), (0.095, 0)]
        for easing in [Easing.linear, .easeOut, .easeInOut] {
            let anim = Curve.tweenProportional(duration: 0.1, easing: easing)
            var store = AnimationStore()
            store.set(id, x, 0)
            let track = store.animate(id, x, to: 1, anim: anim)
            var ratio = 1.0, start = 0.0, duration = 0.1
            for (time, value) in flips {
                store.tickAt(time)
                let t = min(1, max(0, (time - start) / duration))
                let p = Double(easing.sample(Float(t)))
                ratio = min(1, abs(p * ratio + (1 - ratio)))
                start = time
                duration = 0.1 * ratio
                store.animate(id, x, to: value, anim: anim)
                #expect(abs(try #require(store.logicalEnd(track)) - (time + duration)) < 2e-5)
            }
            store.tickAt(start + duration + 1e-4)
            #expect(!store.isAnimating(id, x) && store.get(id, x) == 0)
        }
    }

    @Test func fartherAndSameDirectionKeepFullDuration() throws {
        for target: Float in [-2, 0.6] {
            var store = AnimationStore()
            store.set(id, x, 0)
            let track = store.animate(id, x, to: 1, anim: linear)
            store.tickAt(0.03)
            store.animate(id, x, to: target, anim: linear)
            #expect(abs(try #require(store.logicalEnd(track)) - 0.13) < 1e-5)
            if target < 0 {
                store.tickAt(0.06)
                store.animate(id, x, to: 0.3, anim: linear)
                #expect(abs(try #require(store.logicalEnd(track)) - 0.09) < 2e-5)
            }
        }
    }

    @Test func overshootAndImmediateReturn() throws {
        let anim = Curve.tweenProportional(duration: 0.1, easing: .overshoot)
        var store = AnimationStore()
        store.set(id, x, 0)
        let track = store.animate(id, x, to: 1, anim: anim)
        store.tickAt(0.05)
        #expect(try #require(store.get(id, x)) > 1)
        store.animate(id, x, to: 0, anim: anim)
        #expect(abs(try #require(store.logicalEnd(track)) - 0.15) < 1e-5)
        var instant = AnimationStore()
        instant.set(id, scale, 1)
        instant.animate(id, scale, to: 0.96, anim: linear)
        let t = instant.animate(id, scale, to: 1, anim: linear.completion(99))
        #expect(instant.logicalEnd(t) == 0)
        instant.tickAt(0)
        #expect(!instant.isAnimating(id, scale) && instant.get(id, scale) == 1)
        #expect(instant.events.contains(.completed(token: 99, node: id, prop: scale.id, finished: true)))
    }

    @Test func invalidDurationsAlwaysLand() throws {
        for bad: Float in [0, -1, .nan] {
            var store = AnimationStore()
            let anim = Curve.tweenProportional(duration: bad, easing: .easeOut)
            store.set(id, scale, 1)
            for time in [0.0, 0.03] {
                if time > 0 {
                    store.animate(id, scale, to: 1, anim: linear)
                    store.tickAt(time)
                }
                store.animate(id, scale, to: 0.5, anim: anim)
                store.tickAt(time)
                #expect(!store.isAnimating(id, scale))
                #expect(store.get(id, scale) == 0.5)
                let v = try #require(store.sampleVelocity(id, scale))
                #expect(v.isFinite)
            }
        }
    }

    @Test func reducedMotionStillShortensCappedOpacity() throws {
        var store = AnimationStore(pixelScale: 2, reducedMotion: true)
        store.set(id, scale, 1)
        store.animate(id, scale, to: 0.96, anim: linear)
        store.tickAt(0)
        #expect(!store.isAnimating(id, scale) && store.get(id, scale) == 0.96)
        store.set(id, Props.OPACITY, 0)
        let long = Curve.tweenProportional(duration: 0.8, easing: .easeOut)
        let t = store.animate(id, Props.OPACITY, to: 1, anim: long)
        #expect(abs(try #require(store.logicalEnd(t)) - 0.18) < 1e-4)
        store.tickAt(0.09)
        store.animate(id, Props.OPACITY, to: 0, anim: long)
        #expect(abs(try #require(store.logicalEnd(t)) - 0.18) < 1e-4)
        store.tickAt(0.181)
        #expect(store.get(id, Props.OPACITY) == 0)
    }

    @Test func asymmetricPulseNoopAndDelay() throws {
        let press = Curve.tweenProportional(duration: 0.08, easing: .linear)
        let release = Curve.tweenProportional(duration: 0.16, easing: .linear)
        var store = AnimationStore()
        store.set(id, scale, 1)
        let track = store.animate(id, scale, to: 0.96, anim: press)
        store.tickAt(0.02)
        let epoch = store.epoch(track)
        store.animate(id, scale, to: 0.96, anim: press)
        #expect(store.epoch(track) == epoch)
        #expect(abs(try #require(store.logicalEnd(track)) - 0.08) < 1e-6)
        store.animate(id, scale, to: 1, anim: release)
        #expect(abs(try #require(store.logicalEnd(track)) - 0.06) < 1e-5)
        store.tickAt(0.0601)
        store.animate(id, scale, to: 1, anim: release)
        #expect(!store.isAnimating(id, scale))
        var pulse = AnimationStore()
        pulse.set(id, scale, 1)
        pulse.animate(id, scale, to: 0.96, anim: linear)
        pulse.animate(id, scale, to: 1, anim: linear.delay(0.03))
        pulse.tickAt(0.045)
        #expect(abs(try #require(pulse.get(id, scale)) - 0.994) < 1e-5)
        pulse.tickAt(0.0601)
        #expect(pulse.get(id, scale) == 1)
    }

    @Test func colourLanesAndDefaultTween() throws {
        var store = AnimationStore()
        let red = MotionColor.hex(0xff0000)
        let anim = Curve.tweenProportional(duration: 0.1, easing: .linear, as: MotionColor.self)
        store.set(id, Props.FILL, red)
        let track = store.animate(id, Props.FILL, to: .hex(0x0000ff), anim: anim)
        store.tickAt(0.03)
        store.animate(id, Props.FILL, to: red, anim: anim)
        #expect(abs(try #require(store.logicalEnd(track)) - 0.06) < 1e-5)
        store.tickAt(0.0601)
        let color = try #require(store.get(id, Props.FILL))
        #expect(abs(color.r - 1) < 1e-4 && abs(color.g) < 1e-4 && abs(color.b) < 1e-4)
        let regular = Anim<Float>.tween(duration: 0.1, easing: .linear)
        for shortening in [true, false] {
            var mixed = AnimationStore()
            mixed.set(id, x, 0)
            let t = mixed.animate(id, x, to: 1, anim: regular)
            mixed.tickAt(0.03)
            mixed.animate(id, x, to: 0, anim: shortening ? linear : regular)
            let expected = shortening ? 0.06 : 0.13
            #expect(abs(try #require(mixed.logicalEnd(t)) - expected) < 1e-5)
        }
    }

    @Test func animatedValueAndSceneMatchTheStore() throws {
        var value = Animated<Float>(1)
        var store = AnimationStore()
        store.set(id, scale, 1)
        value.animateTo(0.96, anim: linear, at: 0)
        store.animate(id, scale, to: 0.96, anim: linear)
        value.animateTo(0.96, anim: linear, at: 0.02)
        #expect(abs(value.settleTime - 0.1) < 1e-6)
        for (time, target) in [(0.03, Float(1)), (0.045, 0.96)] {
            value.retarget(target, at: time)
            store.setTime(time)
            store.animate(id, scale, to: target, anim: linear)
        }
        for i in 0...20 {
            let t = 0.045 + Double(i) * 0.005
            store.setTime(t)
            #expect(abs(value.sample(at: t) - (try #require(store.sample(id, scale)))) < 1e-5)
        }
        #expect(value.isSettled(at: value.settleTime + 1e-5))
        #expect(value.sample(at: value.settleTime + 1e-5) == 0.96)

        var scene = Scene()
        scene.insert(id, NodeSpec(.fromXYWH(0, 0, 40, 40)), .initial)
        _ = scene.frameAt(0)
        scene.animate(id, scale, to: 0.5, anim: linear)
        _ = scene.frameAt(0.03)
        #expect(abs(try #require(scene.get(id, scale)) - 0.85) < 1e-5)
        scene.animate(id, scale, to: 1, anim: linear)
        _ = scene.frameAt(0.045)
        #expect(abs(try #require(scene.get(id, scale)) - 0.925) < 1e-5)
        #expect(!scene.frameAt(0.0601).animating)
    }

    @Test func springUsesMerge() {
        func sample(_ blend: Blend) -> Float? {
            var store = AnimationStore()
            let anim = Anim<Float>(spring: .smooth).blend(blend)
            store.set(id, x, 0)
            store.animate(id, x, to: 100, anim: anim)
            store.tickAt(0.05)
            store.animate(id, x, to: 0, anim: anim)
            store.tickAt(0.09)
            return store.get(id, x)
        }
        #expect(sample(.merge) == sample(.proportional))
    }
}
