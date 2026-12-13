// crates/rune/src/runtime/motion/live_latch_tests.rs
import Testing
import RuneMotion
@testable import Rune

@Suite("Live rotation, motion metadata and hit geometry")
@MainActor
struct RuntimeLiveRotationTests {
    private struct State {
        var bound = true
        var rotation: Float = 0.25
        var hits = 0
    }

    @Test(arguments: [false, true])
    func overrideAndRestoreAuthoredRotation(native: Bool) throws {
        let angle = Live<Float>(0)
        var views = 0
        let rt = Runtime(state: State(), viewport: Vec2(300, 300), pixelScale: 2) { s, _ in
            views += 1
            var needle: El<State> = el().key("needle").absolute(x: 100, y: 100)
                .size(100, 20).fill(.white).rotate(s.rotation).onPress { $0.hits += 1 }
            if s.bound { needle = needle.liveRotation(angle) }
            return el().size(300, 300).child(needle)
                .child(el().key("static").absolute(x: 10, y: 10).size(40, 20).fill(.white).rotate(.pi / 4))
        }
        func paint(_ time: Double) {
            if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
        }
        func rotation(_ key: String = "needle") -> Float { rt.presentedPose(key)?.rotation ?? .nan }
        paint(0)
        #expect(rotation() == 0)
        #expect(abs(rotation("static") - .pi / 4) < 0.0001)
        let info = try #require(rt.element(byKey: "needle"))
        #expect(info.rect == [100, 100, 100, 20])
        #expect(info.liveIntent != 0)
        let motion = try #require(rt.motionElements().first { rt.elementPath($0.id)?.key == "needle" })
        #expect(motion.flags & MotionElement.LIVE != 0)
        let commits = rt.stats.commits, initialViews = views
        #expect(angle.set(.pi / 2))
        #expect(rt.livePending)
        paint(1.0 / 120)
        #expect(!rt.livePending && !rt.isAnimating)
        #expect(rt.stats.commits == commits && views == initialViews)
        #expect(abs(rotation() - .pi / 2) < 0.00001)
        let turned = try #require(rt.element(byKey: "needle")).rect
        for (actual, expected) in zip(turned, [Float(140), 60, 20, 100]) {
            #expect(abs(actual - expected) < 0.5)
        }
        #expect(!rt.contains("needle", x: 110, y: 110))
        #expect(rt.contains("needle", x: 150, y: 70))
        func click(_ pos: Vec2, _ time: Double) {
            rt.pointerMove(to: pos, at: time)
            rt.pointerDown(at: pos, at: time)
            rt.pointerUp(at: pos, at: time)
            paint(time)
        }
        click(Vec2(110, 110), 0.1)
        #expect(rt.state.hits == 0)
        click(Vec2(150, 70), 0.2)
        #expect(rt.state.hits == 1)
        #expect(!angle.set(.pi / 2))
        #expect(!angle.set(.nan))
        #expect(!rt.livePending)
        for (i, turn) in [-Float.pi / 4, 100 * Float.pi, Float(1.2)].enumerated() {
            #expect(angle.set(turn))
            paint(0.3 + Double(i) * 0.1)
            #expect(abs(rotation() - turn) < 0.0001)
        }
        rt.invalidate()
        paint(0.5)
        #expect(abs(rotation() - 1.2) < 0.0001)
        rt.update { s, tx in s.bound = false; tx.settle() }
        paint(0.6)
        #expect(abs(rotation() - 0.25) < 0.0001)
        rt.update { s, tx in s.rotation = 0; tx.settle() }
        paint(0.7)
        #expect(rotation() == 0)
        #expect(abs(rotation("static") - .pi / 4) < 0.0001)
    }

    @Test(arguments: [false, true])
    func springTweenAndReducedMotion(native: Bool) throws {
        let angle = Live<Float>(0)
        let tween = Tween<Float>.linear(from: 0, to: .pi / 2, duration: 1)
        let rt = Runtime(state: (), viewport: Vec2(200, 200)) { _, _ in
            el().size(200, 200)
                .child(el().key("smooth").size(40, 10).fill(.white)
                    .liveRotation(angle.smooth(Spring(duration: 0.25))))
                .child(el().key("tween").size(40, 10).fill(.white).liveRotation(tween))
        }
        func paint(_ time: Double) {
            if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
        }
        func rotation(_ key: String = "smooth") -> Float { rt.presentedPose(key)?.rotation ?? .nan }
        paint(0)
        let info = try #require(rt.element(byKey: "smooth"))
        #expect(info.liveIntent == 0)
        let motion = try #require(rt.motionElements().first { rt.elementPath($0.id)?.key == "smooth" })
        #expect(motion.flags & MotionElement.LIVE == 0)
        let commits = rt.stats.commits
        angle.set(.pi / 2)
        paint(0.05)
        let mid = rotation()
        #expect(mid > 0 && mid < .pi / 2)
        #expect(rt.stats.commits == commits)
        rt.invalidate()
        paint(0.05)
        #expect(abs(rotation() - mid) < 0.0001)
        for i in 1...180 { paint(0.05 + Double(i) / 120) }
        #expect(abs(rotation() - .pi / 2) < 0.001)
        #expect(abs(rotation("tween") - .pi / 2) < 0.001)
        #expect(!rt.isAnimating && !rt.livePending)
        rt.setSystemReducedMotion(true)
        paint(1.55)
        angle.set(0)
        paint(1.56)
        #expect(abs(rotation()) < 0.001)
    }
}
