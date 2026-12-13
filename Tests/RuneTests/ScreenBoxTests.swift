// crates/rune/src/runtime/paint/screen_box_tests.rs
import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Screen-sized composite boxes")
struct ScreenBoxTests {
    private final class State {
        var taps = 0
        let zoom = Live<Float>(1)
        let width = Live<Float>(120)
        let pan = Live<Vec2>(.zero)
    }

    private func rect<S>(_ rt: Runtime<S>, _ key: String, _ expected: [Float],
                         at source: SourceLocation = #_sourceLocation) throws {
        let actual = try #require(rt.element(byKey: key), sourceLocation: source).rect
        let same = actual.count == expected.count && zip(actual, expected).allSatisfy { abs($0 - $1) < 1e-3 }
        #expect(same, "\(key) expected \(expected) got \(actual)", sourceLocation: source)
    }

    @Test func boxIsLocalAndOffDoesNotAllocate() {
        let base: El<Void> = el().screenBox(false)
        #expect(base._cold == nil)
        let locked = base.screenBox().screenScale(.all)
        #expect(locked.isScreenBox && !base.isScreenBox)
        #expect(locked.resolveScreenScale(.none) == .all)
        #expect(!locked.screenBox(false).isScreenBox)
        #expect(locked.screenBox(false).resolveScreenScale(.none) == .all)
        #expect(!base.screenScale(.all).isScreenBox)
    }

    private func camera() -> Runtime<State> {
        Runtime(state: State(), viewport: Vec2(800, 400), pixelScale: 1) { model, _ in
            let dot: El<State> = el().key("dot").absolute(x: 8, y: 8).size(12, 12).radius(6).bg(.black)
            let time: El<State> = text("11:45").key("time").absolute(x: 30, y: 6).size(64, 16)
                .font(TextStyle(size: 12, weight: 400)).color(.black)
            let pill: El<State> = el().key("pill").absolute(x: 200, y: 80).size(120, 28)
                .origin(0, 0).screenBox().liveWidth(model.width).bg(.white).radius(14)
                .border(1, .black).shadow(Shadow(y: 2, blur: 4, color: .black.alpha(0.25)))
                .onPress { $0.taps += 1 }.child(dot).child(time)
            return el().size(800, 400).child(el().size(600, 300).origin(0, 0).liveScale(model.zoom)
                .child(pill))
        }
    }

    @Test func liveZoomMovesOriginWhilePreservingSubtreeGeometryAndHitBounds() throws {
        for native in [true, false] {
            let rt = camera()
            rt.setPaintKeepStrict(true)
            var initialGlyphSizes: [SIMD2<Float>]?
            for (i, z) in [Float(1), 2, 0.25].enumerated() {
                let t = Double(i) / 60
                rt.state.zoom.set(z)
                if native {
                    let frame = rt.renderFrame(at: t)
                    let sizes = frame.instances.filter { $0.params.y == KIND_GLYPH }.map { SIMD2($0.rect.z, $0.rect.w) }
                    #expect(!sizes.isEmpty)
                    if let initialGlyphSizes { #expect(sizes == initialGlyphSizes) } else { initialGlyphSizes = sizes }
                    #expect(frame.instances.contains { $0.params.y == KIND_SHADOW })
                } else { _ = rt.frame(at: t) }
                try rect(rt, "pill", [200 * z, 80 * z, 120, 28])
                try rect(rt, "dot", [200 * z + 8, 80 * z + 8, 12, 12])
                try rect(rt, "time", [200 * z + 30, 80 * z + 6, 64, 16])
            }
            let before = rt.viewCommitCount
            rt.state.width.set(140)
            _ = rt.renderFrame(at: 0.05)
            try rect(rt, "pill", [50, 20, 140, 28])
            #expect(rt.viewCommitCount == before)
            rt.pointerDown(at: Vec2(178, 34), at: 0.06)
            rt.pointerUp(at: Vec2(178, 34), at: 0.06)
            _ = rt.renderFrame(at: 0.06)
            #expect(rt.state.taps == 1)
            rt.pointerDown(at: Vec2(198, 34), at: 0.08)
            rt.pointerUp(at: Vec2(198, 34), at: 0.08)
            _ = rt.renderFrame(at: 0.08)
            #expect(rt.state.taps == 1 && rt.paintKeepMismatches == 0)
        }
    }

    @Test func ownScaleNestedBoxesAndCaptureUseDeviceScaleOnlyOnce() throws {
        let rt = Runtime(state: (), viewport: Vec2(480, 360), pixelScale: 1) { _, _ in
            let badge: El<Void> = el().key("badge").absolute(x: 8, y: 4).size(16, 12).bg(.white)
            let fixed: El<Void> = el().key("fixed").absolute(x: 36, y: 4).size(16, 12).origin(0, 0)
                .screenBox().bg(.black)
            let card: El<Void> = el().key("card").absolute(x: 80, y: 60).size(100, 40)
                .origin(0, 0).screenBox().scale(1.5).bg(.white).child(badge).child(fixed)
            return el().size(480, 360).origin(0, 0).scale(0.5).child(card)
        }
        for i in 0...1 {
            if i == 0 { _ = rt.frame(at: 0) } else { _ = rt.renderFrame(at: 0.1) }
            try rect(rt, "card", [40, 30, 150, 60])
            try rect(rt, "badge", [52, 36, 24, 18])
            try rect(rt, "fixed", [94, 36, 16, 12])
        }
        let scaled = try rt.paintSubtreeAtScale("card", scale: 2).get()
        let rects = scaled.instances.filter { $0.params.y == KIND_RECT }.map(\.rect)
        #expect(rects.contains(SIMD4(0, 0, 300, 120)))
        #expect(rects.contains(SIMD4(24, 12, 48, 36)))
        #expect(rects.contains(SIMD4(108, 12, 32, 24)))
    }

    @Test func centreAnchorAndZeroScale() throws {
        let rt = Runtime(state: Live<Float>(0.5), viewport: Vec2(400, 200), pixelScale: 1) { zoom, _ in
            el().sizeFull().origin(0, 0).liveScale(zoom).child(
                el().key("box").absolute(x: 160, y: 80).size(80, 40).bg(.white).screenBox())
        }
        _ = rt.renderFrame(at: 0)
        try rect(rt, "box", [60, 30, 80, 40])
        rt.state.set(0)
        let zero = rt.renderFrame(at: 0.1)
        #expect(!zero.instances.contains { $0.params.y == KIND_RECT && $0.rect.z > 0 && $0.rect.w > 0 })
    }

    @Test func cachedAncestorCanReusePanButMustRerasterizeForZoom() throws {
        let rt = Runtime(state: State(), viewport: Vec2(360, 200), pixelScale: 1) { model, _ in
            el().sizeFull().child(el().size(240, 140).origin(0, 0).liveOffset(model.pan)
                .liveScale(model.zoom).cache().bg(.black)
                .child(el().absolute(x: 40, y: 20).size(72, 28).origin(0, 0).bg(.white).screenBox()))
        }
        let painter = CpuPainter(threads: 1)
        painter.registerTracker(rt.residentCacheTracker)
        defer { painter.registerTracker(nil) }
        var target = CpuBootTarget(width: 360, height: 200)
        for index in 0...3 {
            if index == 1 { rt.state.pan.set(Vec2(8, 4)) }
            if index == 2 { rt.state.zoom.set(0.5) }
            if index == 3 { rt.state.pan.set(Vec2(16, 8)) }
            let frame = rt.renderFrame(at: Double(index) / 60)
            _ = try painter.paint(CpuBootScene(frame: frame), into: &target)
            let stats = painter.layerCacheStats()
            #expect(stats.hits == UInt64((index + 1) / 2) && stats.misses == UInt64(index / 2 + 1))
        }
    }
}
