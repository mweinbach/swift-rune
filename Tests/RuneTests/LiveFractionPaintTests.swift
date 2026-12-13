import Testing
import RuneMotion
@testable import Rune

@Suite("Live width and height fractions", .serialized)
struct LiveFractionPaintTests {
    private final class State {
        var active = true
        var views = 0
        var taps = 0
        let fractions = (0..<6).map { _ in Live<Float>(1) }
        let scale = Live<Float>(2)
        let offset = Live<Vec2>(Vec2(10, 5))
        let box = Live<SIMD4<Float>>(.zero)
        let tween = Tween<Float>.linear(from: 0, to: 1, duration: 0.2)
    }

    private typealias View = El<State>
    private func expectRect(_ runtime: Runtime<State>, _ key: String, _ expected: [Float],
                            tolerance: Float = 0.01, at source: SourceLocation = #_sourceLocation) throws {
        let actual = try #require(runtime.element(byKey: key), sourceLocation: source).rect
        let matches = actual.count == expected.count && zip(actual, expected).allSatisfy { abs($0 - $1) < tolerance }
        #expect(matches, "\(key) expected \(expected), got \(actual)", sourceLocation: source)
    }

    @Test func threeOriginsClampOvershootAndUnbindWithoutRelayout() throws {
        let runtime = Runtime(state: State(), viewport: Vec2(200, 120), pixelScale: 2) { s, _ in
            s.views += 1
            var bars: View = row().gap(4).child(el().key("left").size(10, 20).bg(.white))
            for i in 0..<3 {
                let bar: View = el().key("h\(i)").size(4, 20).origin(0.5, 1 - Float(i) / 2).bg(.white)
                bars = bars.child(s.active ? bar.liveHFrac(s.fractions[i]) : bar)
            }
            var content: View = col().sizeFull().child(bars.child(el().key("right").size(10, 20).bg(.white)))
            for i in 0..<3 {
                let line: View = el().key("w\(i)").size(40, 6).origin(Float(i) / 2, 0.5).bg(.white)
                content = content.child(s.active ? line.liveWFrac(s.fractions[3 + i]) : line)
            }
            return content
        }
        runtime.setPaintKeepStrict(true)
        _ = runtime.renderFrame(at: 0)
        let views = runtime.state.views, commits = runtime.commitCount
        let left = try #require(runtime.element(byKey: "left")).rect
        let right = try #require(runtime.element(byKey: "right")).rect
        for fraction in runtime.state.fractions { fraction.set(0.5) }
        let frame = runtime.renderFrame(at: 1.0 / 120)
        #expect(!frame.instances.contains { $0.params.y == KIND_LAYER })
        for i in 0..<3 {
            try expectRect(runtime, "h\(i)", [14 + Float(i) * 8, 10 - Float(i) * 5, 4, 10])
            try expectRect(runtime, "w\(i)", [Float(i) * 10, 20 + Float(i) * 6, 20, 6])
        }
        try expectRect(runtime, "left", left)
        try expectRect(runtime, "right", right)
        for (binding, value) in zip(runtime.state.fractions, [0, -0.4, Float.nan, 0, 1.25, -2]) {
            let written = binding.set(value)
            #expect(written == value.isFinite)
        }
        _ = runtime.renderFrame(at: 2.0 / 120)
        try expectRect(runtime, "h0", [14, 20, 4, 0])
        try expectRect(runtime, "h1", [22, 10, 4, 0])
        try expectRect(runtime, "h2", [30, 0, 4, 10])
        try expectRect(runtime, "w0", [0, 20, 0, 6])
        try expectRect(runtime, "w1", [-5, 26, 50, 6])
        try expectRect(runtime, "w2", [40, 32, 0, 6])
        #expect(runtime.commitCount == commits)
        #expect(runtime.state.views == views)
        runtime.update(at: 3.0 / 120) { s, _ in s.active = false }
        _ = runtime.renderFrame(at: 3.0 / 120)
        try expectRect(runtime, "h0", [14, 0, 4, 20])
        try expectRect(runtime, "w0", [0, 20, 40, 6])
    }

    @Test func fractionsComposeWithRotationScaleOffsetsHitAndReport() throws {
        let runtime = Runtime(state: State(), viewport: Vec2(200, 200), pixelScale: 2) { s, _ in
            let combined: View = el().key("composed").absolute(x: 10, y: 10).size(20, 40)
                .origin(0.5, 1).bg(.white).liveHFrac(s.fractions[0]).liveScale(s.scale)
                .liveOffset(s.offset).drawnRectInto(s.box)
            let button: View = el().key("hit").absolute(x: 100, y: 20).size(20, 40)
                .origin(0.5, 1).bg(.white).liveHFrac(s.fractions[0]).onPress { $0.taps += 1 }
            let rotated: View = el().key("turned").absolute(x: 140, y: 20).size(10, 40)
                .rotate(Float(Double.pi * 0.5)).bg(.white).liveHFrac(s.fractions[0])
            return el().sizeFull().child(combined).child(button).child(rotated)
        }
        runtime.state.fractions[0].set(0.5)
        runtime.setPaintKeepStrict(true)
        _ = runtime.renderFrame(at: 0)
        try expectRect(runtime, "composed", [10, 15, 40, 40])
        #expect(runtime.state.box.get() == SIMD4(10, 15, 40, 40))
        try expectRect(runtime, "turned", [135, 35, 20, 10])
        func click(_ y: Float, _ now: Double) {
            runtime.pointerDown(at: Vec2(110, y), at: now)
            runtime.pointerUp(at: Vec2(110, y), at: now)
            _ = runtime.renderFrame(at: now)
        }
        click(30, 0.01)
        #expect(runtime.state.taps == 0)
        click(50, 0.02)
        #expect(runtime.state.taps == 1)
        runtime.state.fractions[0].set(0)
        _ = runtime.renderFrame(at: 0.03)
        click(50, 0.04)
        #expect(runtime.state.taps == 1)
    }

    private func pixels(_ rt: Runtime<State>, at time: Double) throws -> [UInt8] {
        let scene = CpuBootScene(frame: rt.renderFrame(at: time))
        var target = CpuBootTarget(width: scene.size.0, height: scene.size.1)
        _ = try CpuBoot.paint(scene, into: &target, threads: 1)
        return target.pixels
    }

    @Test func progressMeterPreservesCircularCapsAtTwoPixelScale() throws {
        let runtime = Runtime(state: State(), viewport: Vec2(32, 32), pixelScale: 2) { s, _ in
            let bar: View = el().size(3, 22).radius(1.5).bg(.white).liveHFrac(s.fractions[0])
            return row().sizeFull().p(5).gap(6)
                .child(bar.key("bottom").origin(0.5, 1))
                .child(bar.key("center").origin(0.5, 0.5))
        }
        runtime.clearColor = .black
        runtime.setPaintKeepStrict(true)
        let full = try pixels(runtime, at: 0)
        try #require(full.count == 64 * 64 * 4)
        let commits = runtime.commitCount
        func sample(_ plane: [UInt8], _ x: Int, _ y: Int) -> UInt8 { plane[(y * 64 + x) * 4] }
        for x in 10...15 { #expect(sample(full, x, 32) == 255) }
        #expect(sample(full, 9, 32) == 0)
        #expect(sample(full, 16, 32) == 0)
        #expect(sample(full, 10, 10) < 100)
        #expect(sample(full, 12, 10) > 200)

        runtime.state.fractions[0].set(0.5)
        let half = try pixels(runtime, at: 0.01)
        try expectRect(runtime, "bottom", [5, 16, 3, 11])
        try expectRect(runtime, "center", [14, 10.5, 3, 11])
        #expect(sample(half, 13, 20) == 0)
        #expect(sample(half, 31, 14) == 0)
        #expect(sample(half, 31, 50) == 0)
        for x in 10...15 {
            #expect(sample(half, x, 42) == 255)
            #expect(sample(half, x, 32) == sample(full, x, 10))
            #expect(sample(half, x + 18, 32) == 255)
        }
        runtime.state.fractions[0].set(0)
        let empty = try pixels(runtime, at: 0.02)
        #expect((0..<64).allSatisfy { sample(empty, 13, $0) == 0 && sample(empty, 31, $0) == 0 })
        #expect(runtime.commitCount == commits)
    }

    @Test func horizontalProgressMeterKeepsItsHeightAndLeadingEdge() throws {
        let runtime = Runtime(state: State(), viewport: Vec2(60, 20), pixelScale: 2) { s, _ in
            col().sizeFull().p(4)
                .child(el().key("fill").size(40, 6).radius(3).origin(0, 0.5).bg(.white).liveWFrac(s.fractions[0]))
        }
        runtime.clearColor = .black
        runtime.state.fractions[0].set(0.5)
        let raster = try pixels(runtime, at: 0)
        try #require(raster.count == 120 * 40 * 4)
        try expectRect(runtime, "fill", [4, 4, 20, 6])
        func sample(_ x: Int, _ y: Int) -> UInt8 { raster[(y * 120 + x) * 4] }
        #expect(sample(28, 8) == 255)
        #expect(sample(28, 19) == 255)
        #expect(sample(49, 14) == 0)
        #expect(sample(47, 14) > 200)
        #expect(sample(47, 8) < 40)
    }

    @Test func asymmetricRestAndLiveOnlyDriveTheBarWithoutRebuilding() throws {
        let runtime = Runtime(state: State(), viewport: Vec2(120, 60), pixelScale: 1) { s, _ in
            s.views += 1
            let binding = s.fractions[0].smooth(.smooth(duration: 0.15)).rest(.smooth(duration: 0.6))
            let bar: View = el().key("bar").size(10, 40).origin(0.5, 1).bg(.white).liveHFrac(binding)
            let progress: View = el().key("progress").size(80, 10).origin(0, 0.5).bg(.white).liveWFrac(s.tween)
            let button: View = el().key("button").size(20, 20).onPress { state, tx in
                state.fractions[0].set(0.8)
                tx.liveOnly()
            }
            return row().sizeFull().child(bar).child(progress).child(button)
        }
        runtime.setSystemReducedMotion(false)
        runtime.checkLiveOnly(false)
        runtime.state.fractions[0].set(0.2)
        _ = runtime.renderFrame(at: 0)
        let commits = runtime.commitCount, views = runtime.state.views
        try expectRect(runtime, "bar", [0, 32, 10, 8])
        try expectRect(runtime, "progress", [10, 0, 0, 10])
        _ = runtime.renderFrame(at: 0.1)
        #expect(runtime.isAnimating)
        try expectRect(runtime, "progress", [10, 0, 40, 10], tolerance: 0.5)
        _ = runtime.renderFrame(at: 0.25)
        try expectRect(runtime, "progress", [10, 0, 80, 10])
        runtime.pointerDown(at: Vec2(100, 10), at: 0.25)
        runtime.pointerUp(at: Vec2(100, 10), at: 0.25)
        _ = runtime.renderFrame(at: 0.30)
        let bar = try #require(runtime.element(byKey: "bar"))
        #expect(runtime.isAnimating)
        #expect(bar.moving)
        let rise = bar.rect[3] - 8
        #expect(rise > 6 && bar.rect[3] < 32)
        var now = 0.30
        for _ in 0..<240 where runtime.isAnimating {
            now += 1.0 / 120
            _ = runtime.renderFrame(at: now)
        }
        #expect(!runtime.isAnimating)
        try expectRect(runtime, "bar", [0, 8, 10, 32])
        runtime.state.fractions[0].set(0.2)
        _ = runtime.renderFrame(at: now + 0.05)
        #expect(runtime.isAnimating)
        let fall = try 32 - #require(runtime.element(byKey: "bar")).rect[3]
        #expect(fall > 0 && fall < rise)
        #expect(runtime.commitCount == commits)
        #expect(runtime.state.views == views)
    }

    @Test func proportionalReversalUsesOnlyDistanceAlreadyTravelled() throws {
        let runtime = Runtime(state: State(), viewport: Vec2(300, 100), pixelScale: 1) { s, _ in
            s.views += 1
            // Curve::tween_proportional deliberately clears inherited velocity.
            // Anim.tween(..., blend: .proportional) preserves it in Swift.
            let anim = Curve.tweenProportional(duration: 0.1, easing: .linear)
            let bar: View = el().size(100, 100).origin(0, 0).bg(.white)
            return row().sizeFull()
                .child(bar.key("scale").liveScale(s.fractions[0].smoothWith(anim)))
                .child(bar.key("width").liveWFrac(s.fractions[1].smoothWith(anim)))
                .child(bar.key("height").liveHFrac(s.fractions[2].smoothWith(anim)))
        }
        runtime.setSystemReducedMotion(false)
        _ = runtime.renderFrame(at: 0)
        let commits = runtime.commitCount, views = runtime.state.views
        runtime.state.fractions[0].set(0.5)
        runtime.state.fractions[1].set(0)
        runtime.state.fractions[2].set(0)
        _ = runtime.renderFrame(at: 0.03)
        #expect(runtime.isAnimating)
        try expectRect(runtime, "scale", [0, 0, 85, 85], tolerance: 1)
        try expectRect(runtime, "width", [100, 0, 70, 100], tolerance: 1)
        try expectRect(runtime, "height", [200, 0, 100, 70], tolerance: 1)
        for i in 0..<3 { runtime.state.fractions[i].set(1) }
        _ = runtime.renderFrame(at: 0.045)
        try expectRect(runtime, "scale", [0, 0, 92.5, 92.5], tolerance: 1)
        try expectRect(runtime, "width", [100, 0, 85, 100], tolerance: 1)
        try expectRect(runtime, "height", [200, 0, 100, 85], tolerance: 1)
        _ = runtime.renderFrame(at: 0.061)
        for (i, key) in ["scale", "width", "height"].enumerated() {
            try expectRect(runtime, key, [Float(i) * 100, 0, 100, 100])
        }
        #expect(!runtime.isAnimating)
        #expect(runtime.commitCount == commits)
        #expect(runtime.state.views == views)
    }
}
