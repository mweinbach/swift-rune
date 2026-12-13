// crates/rune/src/window/state/opacity_tests.rs and tooling/virtual_desktop/tests.rs
import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Whole-window opacity")
struct WindowOpacityTests {
    private typealias Opacity = WindowOpacity
    private let spring = Spring(duration: 0.3, bounce: 0)

    @Test func encodingClampsNonFiniteInputsAndRoundsAlpha() {
        #expect(Opacity.decode(0) == 1)
        #expect(Opacity.encode(1) == 0)
        for (value, target, alpha) in [(Float.nan, Float(1), UInt8(255)), (.infinity, 1, 255),
                                       (-.infinity, 0, 0), (-2, 0, 0), (-0.0, 0, 0),
                                       (0.2, 0.2, 51), (0.5, 0.5, 128), (0.99, 0.99, 252), (2, 1, 255)] {
            #expect(Opacity.clamp(value).bitPattern == target.bitPattern)
            #expect(Opacity.decode(Opacity.encode(value)) == target)
            #expect(Opacity.alpha(value) == alpha)
        }
    }

    @Test func continuousSamplingReportsOnlyChangesAndOneFinalTarget() {
        let state = Opacity()
        #expect(!state.isTouched && !state.isAnimating && state.current == 1)
        #expect(state.step(now: 0, reducedMotion: false, painting: true) == nil)
        state.set(.init(0.4, spring: spring), now: 0, reducedMotion: false, painting: true)
        #expect(state.isAnimating && state.target == 0.4)
        #expect(state.step(now: 0, reducedMotion: false, painting: true) == 1)
        var previous: Float = 1
        var between = false
        for i in 1...120 {
            if let next = state.step(now: Double(i) / 60, reducedMotion: false, painting: true) {
                #expect(next <= previous && next >= 0.4)
                if next > 0.45 && next < 0.95 { between = true }
                previous = next
            }
        }
        #expect(between && previous == 0.4 && !state.isAnimating)
        #expect(state.step(now: 3, reducedMotion: false, painting: true) == nil)
        state.markNativeDirty()
        #expect(state.step(now: 3, reducedMotion: false, painting: true) == 0.4)
    }

    @Test func bouncySpringKeepsOvershootOffTheNativeSurface() {
        let state = Opacity()
        for (time, target) in [(0.0, Float(0)), (4, 1)] {
            let request = WindowOpacityRequest(target, spring: Spring(duration: 0.32, bounce: 0.6))
            state.set(request, now: time, reducedMotion: false, painting: true)
            for i in 1...360 {
                _ = state.step(now: time + Double(i) / 120, reducedMotion: false, painting: true)
                #expect((0...1).contains(state.current))
            }
            #expect(state.current == target && !state.isAnimating)
        }
    }

    @Test func retargetPreservesPositionAndVelocity() {
        let state = Opacity()
        let spring = Spring(duration: 0.4, bounce: 0)
        state.set(.init(0, spring: spring), now: 0, reducedMotion: false, painting: true)
        _ = state.step(now: 0.08, reducedMotion: false, painting: true)
        let atTurn = state.current
        #expect(atTurn > 0.2 && atTurn < 0.95)
        state.set(.init(0.9, spring: spring), now: 0.08, reducedMotion: false, painting: true)
        #expect(state.current == atTurn)
        _ = state.step(now: 0.09, reducedMotion: false, painting: true)
        #expect(state.current < atTurn)
        #expect(state.step(now: 2, reducedMotion: false, painting: true) == 0.9)
        #expect(!state.isAnimating)
    }

    @Test func snapsWhenInstantHiddenOrReducedAndLandsOnOcclusion() {
        for (motion, reduced, painting) in [(nil as Spring?, false, true), (Spring.none, false, true),
                                            (spring, true, true), (spring, false, false)] {
            let state = Opacity()
            state.set(.init(0.35, spring: motion), now: 0, reducedMotion: reduced, painting: painting)
            #expect(state.current == 0.35 && !state.isAnimating)
        }
        let state = Opacity()
        state.set(.init(0), now: 0, reducedMotion: false, painting: true)
        state.set(.init(1, spring: spring), now: 0, reducedMotion: false, painting: true)
        #expect(!Opacity.shouldLandOnOcclude(current: state.current, target: state.target, animating: state.isAnimating))
        #expect(Opacity.shouldLandOnOcclude(current: 0.5, target: 0, animating: true))
        #expect(!Opacity.shouldLandOnOcclude(current: 0.5, target: 0.5, animating: false))
        #expect(state.land() == 1)
        #expect(!state.isAnimating)
    }

    @Test func liveSmoothingPulseSnapAndUnsubscribe() {
        let live = Live<Float>(0.8)
        let state = Opacity()
        let wake = LiveWake {}
        let leave = Spring(duration: 0.15, bounce: 0)
        state.bind(live.smooth(spring).rest(leave), now: 0, reducedMotion: false, painting: true, wake: wake)
        #expect(state.current == 0.8 && !state.isAnimating)
        state.setWakeVisible(false)
        live.set(0.2)
        #expect(!state.takeWake())
        state.setWakeVisible(true)
        #expect(state.takeWake())
        #expect(state.hasPendingLive)
        _ = state.step(now: 0.05, reducedMotion: false, painting: true)
        #expect(!state.hasPendingLive && state.isAnimating)
        _ = state.step(now: 0.1, reducedMotion: false, painting: true)
        #expect(state.current < 0.8 && state.current > 0.2)
        #expect(state.step(now: 1.5, reducedMotion: false, painting: true) == 0.2)
        live.snap(-.infinity)
        #expect(state.step(now: 1.6, reducedMotion: false, painting: true) == 0)
        #expect(!live.snap(.nan))
        live.snap(.infinity)
        #expect(state.step(now: 1.7, reducedMotion: false, painting: true) == 1)
        _ = live.pulse(active: 0.3, rest: 0.9, holdSeconds: 0.1)
        _ = state.step(now: 2, reducedMotion: false, painting: true)
        #expect(state.isAnimating && state.target == 0.9)
        _ = state.step(now: 2.12, reducedMotion: false, painting: true)
        _ = state.step(now: 4, reducedMotion: false, painting: true)
        #expect(!state.isAnimating && state.current == 0.9)
        _ = state.takeWake()
        state.set(.init(0.5), now: 4.1, reducedMotion: false, painting: true)
        live.set(0.1)
        #expect(!wake.isVisiblePending && !state.takeWake())
        #expect(state.step(now: 4.2, reducedMotion: false, painting: true) == 0.5)
    }

    @Test func movingOverridesCarryAndQuietStorageUpdatesPayload() {
        let state = Opacity()
        let live = Live<Float>(0.5)
        state.bind(live.smooth(spring), now: 0, reducedMotion: false, painting: true)
        live.setWithVelocity(0.7, velocity: -5)
        _ = state.step(now: 0, reducedMotion: false, painting: true)
        #expect(state.rawState(0).1 == -5)
        live.storeQuiet(0.8)
        _ = state.step(now: 0.05, reducedMotion: false, painting: true)
        #expect(state.target == 0.8)
        live.pulse(active: 1, rest: 0.3, holdSeconds: 2)
        _ = state.step(now: 1, reducedMotion: true, painting: true)
        #expect(state.current == 0.3 && !state.isAnimating)
    }

    @Test func linearClockStartsAtBindingAndDelaysOnlySmoothChanges() {
        let state = Opacity()
        let tween = Tween<Float>.linear(from: 0, to: 1, duration: 0.2)
        state.bind(tween.binding, now: 5, reducedMotion: false, painting: true)
        #expect(state.isAnimating && state.current == 0)
        _ = state.step(now: 5.1, reducedMotion: false, painting: true)
        #expect(abs(state.current - 0.5) < 0.001)
        _ = state.step(now: 5.3, reducedMotion: false, painting: true)
        #expect(state.current == 1 && !state.isAnimating)
        let live = Live<Float>(1)
        let anim = Anim<Float>(curve: .tween(duration: 0.2, easing: .linear), delay: 0.1)
        state.bind(live.smoothWith(anim), now: 6, reducedMotion: false, painting: true)
        live.set(0)
        _ = state.step(now: 6, reducedMotion: false, painting: true)
        _ = state.step(now: 6.05, reducedMotion: false, painting: true)
        #expect(state.current == 1 && state.isAnimating)
        _ = state.step(now: 6.2, reducedMotion: false, painting: true)
        #expect(abs(state.current - 0.5) < 0.0001)
        _ = state.step(now: 6.35, reducedMotion: false, painting: true)
        #expect(state.current == 0 && !state.isAnimating)
    }

    @Test func handleQueuesClampedTargetsAndStopsWhenClosed() {
        let window = WindowHandle(key: "hud")
        #expect(window.opacity() == 1)
        window.setOpacity(0.4)
        #expect(window.opacity() == 0.4)
        window.setOpacity(.nan)
        #expect(window.opacity() == 1)
        window.setOpacity(-5)
        #expect(window.opacity() == 0)
        window.setOpacity(.infinity)
        window.setOpacity(0.3, spring: spring)
        #expect(window.opacity() == 1)
        let live = Live<Float>(0.65)
        window.bindOpacity(live.smooth(spring))
        #expect(window.opacity() == 0.65)
        let events = window.takeHeadless().map(\.request)
        #expect(events == [.opacity(.init(0.4)), .opacity(.init(1)), .opacity(.init(0)), .opacity(.init(1)),
                           .opacity(.init(0.3, spring: spring)), .bindOpacity(live.smooth(spring))])
        window.markClosed()
        window.setOpacity(0.1)
        window.bindOpacity(Live<Float>(1))
        window.setTransparent(true)
        #expect(window.opacity() == 0.65 && !window.headlessPending)
    }

    @Test func transactionResolvesSpringAtCommit() {
        let rt = Runtime(state: 0, viewport: Vec2(200, 120)) { _, _ in el() }
        rt.update { _, tx in
            tx.setWindowOpacity(0.9)
            tx.setWindowOpacity(0.4)
        }
        #expect(rt.takeWindowOpacityRequest() == .init(0.4, spring: MotionTokens.DEFAULT))
        #expect(rt.takeWindowOpacityRequest() == nil)
        let color = Spring(duration: 0.18, bounce: 0)
        rt.update { _, tx in
            tx.colorMotion(color)
            tx.setWindowOpacity(1.5)
        }
        #expect(rt.takeWindowOpacityRequest() == .init(1, spring: color))
        rt.update { _, tx in
            tx.colorMotion(color)
            tx.setWindowOpacity(-0.2)
            tx.motion(spring)
        }
        #expect(rt.takeWindowOpacityRequest() == .init(0, spring: spring))
        rt.update { _, tx in
            tx.instant()
            tx.setWindowOpacity(.nan)
        }
        #expect(rt.takeWindowOpacityRequest() == .init(1))
        rt.setSystemReducedMotion(true)
        _ = rt.frame(at: 0)
        rt.update { _, tx in
            tx.motion(spring)
            tx.setWindowOpacity(0.25)
            tx.setWindowTransparent(true)
            tx.setWindowTransparent(false)
            tx.setWindowBackdrop(.mica)
        }
        #expect(rt.takeWindowOpacityRequest() == .init(0.25))
        #expect(rt.takeWindowTransparentRequest() == false)
        #expect(rt.takeWindowBackdrop() == .mica)
        #expect(rt.takeWindowTransparentRequest() == nil)
    }

    @Test func zeroOpacityPassesHitsWithoutDroppingFocus() {
        let desktop = VirtualDesktop.single(scale: 1)
        func make(_ key: String) -> DesktopWindow<Int> {
            let app = App<Int>(title: key, size: Vec2(200, 200), state: 0) { _, _ in el() }
            var spec = AppWindowSpec(app: app, key: key)
            spec.options.position = (0, 0)
            let window = DesktopWindow(key: key, spec: spec, scale: 1)
            window.hostHandle = WindowHandle(key: key)
            window.start(desktop: desktop)
            return window
        }
        let bottom = make("bottom")
        let top = make("top")
        let desk = VirtualDesk(members: [bottom, top])
        let handle = top.hostHandle!
        #expect(top.opacity == 1)
        #expect(desk.hit(at: (50, 50)) == 1)
        handle.setOpacity(0.4, spring: spring)
        _ = top.drain(desktop: desktop, t: 0)
        top.advance(dt: 0)
        var between = false
        for _ in 1...120 {
            top.advance(dt: 1 / 60)
            if top.opacity > 0.45 && top.opacity < 0.95 { between = true }
            #expect(desk.hit(at: (50, 50)) == 1)
        }
        #expect(between && top.opacity == 0.4 && handle.opacity() == 0.4)
        handle.setOpacity(0)
        _ = top.drain(desktop: desktop, t: 2.5)
        top.advance(dt: 1 / 60)
        #expect(top.opacity == 0 && desk.hit(at: (50, 50)) == 0)
        #expect(desk.focus.focusedIndex == 1)
        let live = Live<Float>(0.25)
        handle.bindOpacity(live)
        _ = top.drain(desktop: desktop, t: 2.6)
        top.advance(dt: 1 / 60)
        #expect(top.opacity == 0.25 && desk.hit(at: (50, 50)) == 1)
        live.set(0.75)
        top.advance(dt: 1 / 60)
        #expect(top.opacity == 0.75 && handle.opacity() == 0.75)
        top.runtime.update { _, tx in
            tx.instant()
            tx.setWindowOpacity(0.6)
        }
        top.advance(dt: 1 / 60)
        live.set(0)
        top.advance(dt: 1 / 60)
        #expect(top.opacity == 0.6 && handle.opacity() == 0.6)
    }

    @Test func compositorScalesPremultipliedColorAndShadowInLinearLight() {
        let backdrop = [UInt8](repeating: 255, count: 32 * 32 * 4)
        let pixels = Array(repeating: [255, 0, 0, 255] as [UInt8], count: 16 * 16).flatMap { $0 }
        func frame(_ alpha: Float) -> [UInt8] {
            DesktopComposite.compositeFrame(
                backdropRGBA: backdrop, width: 32, height: 32, scale: 1,
                windows: [(pixels, 16, 16, (8, 8), 0, true, false)], opacities: [alpha]
            ).rgba
        }
        #expect(frame(0) == backdrop)
        let full = frame(1)
        let half = frame(0.5)
        let center = (16 * 32 + 16) * 4
        let shadow = (26 * 32 + 16) * 4
        #expect(Array(full[center..<(center + 4)]) == [255, 0, 0, 255])
        #expect(half[center] > 240 && half[center + 1] > 150 && half[center + 1] < 188)
        #expect(full[shadow] < half[shadow] && half[shadow] < 255)
    }
}
