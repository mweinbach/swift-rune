import Testing
import RuneMotion
@testable import Rune

@Suite("Camera zoom and screen-sized map labels")
struct ScreenUnitZoomTests {
    private func strokes(_ frame: RenderFrame) -> [RenderInstance] {
        frame.instances.filter { $0.params.y == KIND_SEGMENT }
    }

    private func glyphHeights(_ frame: RenderFrame) -> [Float] {
        frame.instances.filter { $0.params.y == KIND_GLYPH }.map { $0.rect.w }.sorted()
    }

    @Test func strokesAndLabelAnchorsFollowZoomWithoutRerasterizingAtTheNewScale() throws {
        var plan = Shape()
        for i in 0..<64 {
            let x = Float(i % 8) * 200 + 20
            let y = Float(i / 8) * 125 + 12.5
            let a = Vec2(x, y)
            let b = i % 2 == 0 ? Vec2(x + 160, y) : Vec2(x, y + 100)
            plan = plan.line(a, b, width: 1, cap: .butt, color: .white)
        }
        let map = plan
        let labels: [(String, Float, Float)] = [
            ("Hamburgefonstiv", 48, 60), ("Living room 24.5 m²", 420, 180), ("Section A–A", 660, 420),
            ("Grid 1200 × 800", 180, 470), ("Level 1", 780, 90), ("Door D-07", 520, 520)
        ]
        func camera(useMode: Bool) -> Runtime<Live<Float>> {
            Runtime(state: Live(Float(1)), viewport: Vec2(960, 600), pixelScale: 1) { zoom, _ in
                let base: El<Live<Float>> = el().key("camera").size(960, 600)
                var cam = useMode ? base.liveScale(zoom.binding).scaleMode(.screenUnits) : base.liveScaleScreen(zoom, .all)
                cam = cam.child(el().size(1_600, 1_000).shape(map))
                for (i, label) in labels.enumerated() {
                    let tag: El<Live<Float>> = text(label.0).key("label-\(i)")
                        .font(TextStyle(size: 14, weight: 400)).color(.white)
                    cam = cam.child(tag.absolute(x: label.1, y: label.2))
                }
                return el().size(960, 600).bg(.black).clipRounded(0).child(cam)
            }
        }
        let a = camera(useMode: false), b = camera(useMode: true)
        let initial = a.renderFrame(at: 0)
        let peer = b.renderFrame(at: 0)
        #expect(initial.instances == peer.instances)
        let lines = strokes(initial)
        try #require(lines.count == 64)
        #expect(lines.allSatisfy { abs($0.params.x * 2 - 1) < 0.0001 })
        let heights = glyphHeights(initial)
        try #require(!heights.isEmpty)
        let boxes = try labels.indices.map { i in try #require(a.element(byKey: "label-\(i)")?.rect) }
        let pivot = SIMD4<Float>(480, 300, 480, 300)
        for step in 1...16 {
            let k = 1 - 0.75 * Float(step) / 16
            let now = Double(step) / 60
            a.state.set(k)
            b.state.set(k)
            let moved = a.renderFrame(at: now)
            let alternate = b.renderFrame(at: now)
            let identical = moved.instances == alternate.instances
            #expect(identical, "modes diverged at zoom \(k)")
            let segments = strokes(moved)
            try #require(segments.count == lines.count)
            var deviation: Float = 0
            for (base, item) in zip(lines, segments) {
                let expected = pivot + (base.radii - pivot) * k
                for i in 0...3 { deviation = max(deviation, abs(item.radii[i] - expected[i])) }
            }
            #expect(deviation <= 0.6)
            #expect(segments.allSatisfy { abs($0.params.x * 2 - 1) < 0.0001 })
            let glyphs = glyphHeights(moved)
            try #require(!glyphs.isEmpty)
            #expect(glyphs[glyphs.count / 2] == heights[heights.count / 2])
            #expect(glyphs.last == heights.last)
            for (i, box) in boxes.enumerated() {
                let item = try #require(a.element(byKey: "label-\(i)"))
                #expect(item.scale == 1)
                for axis in 0...1 {
                    let extent = box[axis + 2]
                    #expect(abs(item.rect[axis + 2] - extent) <= 0.05)
                    let base = box[axis] + 0.5 * extent
                    let center = item.rect[axis] + 0.5 * item.rect[axis + 2]
                    #expect(abs(center - (pivot[axis] + (base - pivot[axis]) * k)) <= 0.1)
                }
            }
        }
        let settled = a.renderFrame(at: 0.55)
        #expect(strokes(settled).allSatisfy { abs($0.params.x * 2 - 1) < 0.0001 })
        let settledHeights = glyphHeights(settled)
        try #require(!settledHeights.isEmpty)
        #expect(settledHeights[settledHeights.count / 2] == heights[heights.count / 2])
        let idle = a.renderFrame(at: 0.6)
        #expect(idle.instances == settled.instances)
    }

    @Test func ordinaryLiveScaleStillShrinksTextAndZeroZoomCollapsesBoth() throws {
        let line = Shape().line([0, 0], [50, 0], width: 1, cap: .butt, color: .white)
        func make(mode: ScreenScale, zoom: Float) -> Runtime<Live<Float>> {
            Runtime(state: Live(zoom), viewport: Vec2(200, 200), pixelScale: 1) { value, _ in
                let group: El<Live<Float>> = el().size(200, 200).liveScale(value.binding)
                    .child(el().size(50, 50).shape(line))
                    .child(text("Hidden").key("lbl").size(80, 24).font(TextStyle(size: 18)))
                return mode.any ? group.screenScale(mode) : group
            }
        }
        let normal = make(mode: .none, zoom: 1)
        let initial = normal.renderFrame(at: 0)
        let baseline = glyphHeights(initial)
        try #require(!baseline.isEmpty)
        #expect(strokes(initial).first?.params.x == 0.5)
        normal.state.set(0.25)
        #expect(strokes(normal.renderFrame(at: 0.016)).first?.params.x == 0.125)
        let end = normal.renderFrame(at: 0.3)
        #expect(strokes(end).first?.params.x == 0.125)
        let smaller = glyphHeights(end)
        try #require(!smaller.isEmpty)
        #expect(smaller[smaller.count / 2] < 0.75 * baseline[baseline.count / 2])
        #expect(normal.element(byKey: "lbl")?.scale == 0.25)
        let collapsed = make(mode: .all, zoom: 0)
        let zero = collapsed.renderFrame(at: 0)
        #expect(strokes(zero).allSatisfy { $0.params.x == 0 })
        let label = try #require(collapsed.element(byKey: "lbl"))
        #expect(label.rect[2] == 0 && label.rect[3] == 0)
    }

    @MainActor @Test(arguments: [false, true])
    func cpuLayerHitsAcrossPansAndRerasterizesForZoom(descendantOnly: Bool) throws {
        let pan = Live<Vec2>(.zero), zoom = Live<Float>(1)
        let rt = Runtime<Void>(state: (), viewport: Vec2(240, 160), pixelScale: 1) { _, _ in
            let line = Shape().line([4, 16], [44, 16], width: 1, cap: .butt, color: .white)
            let stroke: El<Void> = el().size(48, 32).shape(line)
            let label: El<Void> = text("Wide map label").size(120, 18).origin(0, 0)
                .bg(Color(r: 0.2, g: 0.2, b: 0.25, a: 1)).color(.white).absolute(x: 4, y: 4)
            let card: El<Void> = el().key("cached").size(48, 32).cache()
                .bg(Color(r: 0.15, g: 0.25, b: 0.4, a: 1))
                .child(descendantOnly ? stroke.nonScalingStrokes() : stroke)
                .child(descendantOnly ? label.screenText() : label)
            let cam: El<Void> = el().size(160, 120).origin(0, 0).liveOffset(pan)
            let scaled = descendantOnly ? cam.liveScale(zoom.binding) : cam.liveScaleScreen(zoom, .all)
            return el().size(240, 160).bg(.black).child(scaled.child(card))
        }
        let painter = CpuPainter(threads: 1)
        painter.registerTracker(rt.residentCacheTracker)
        defer { painter.registerTracker(nil) }
        var target = CpuBootTarget(width: 240, height: 160)
        let counts: [(misses: UInt64, hits: UInt64)] = [(1, 0), (1, 1), (2, 1), (2, 2)]
        for (i, count) in counts.enumerated() {
            if i == 1 { pan.set(Vec2(12, 8)) }
            if i == 2 { zoom.set(0.25) }
            if i == 3 { pan.set(Vec2(24, 16)) }
            let frame = rt.renderFrame(at: 0.016 * Double(i))
            if i == 2 {
                let marker = try #require(frame.instances.first { $0.params.y == KIND_LAYER && $0.params.w == 1 })
                #expect(marker.rect.z >= 120)
            }
            _ = try painter.paint(CpuBootScene(frame: frame), into: &target)
            let stats = painter.layerCacheStats()
            #expect(stats.hits == count.hits && stats.misses == count.misses, "step \(i) reported \(stats)")
            #expect(target.pixels.enumerated().contains { $0.offset % 4 < 3 && $0.element > 40 })
        }
    }

    @Test func toggledScreenUnitsProduceTheSameInstancesAsAFreshPaint() {
        func make(_ mode: ScreenScale, _ zoom: Live<Float>) -> Runtime<ScreenScale> {
            Runtime(state: mode, viewport: Vec2(300, 200), pixelScale: 1) { current, _ in
                let line = Shape().line([10, 10], [110, 10], width: 2, cap: .butt, color: .white)
                return el().size(300, 200).origin(0, 0).liveScaleScreen(zoom, current)
                    .child(el().size(120, 40).shape(line))
                    .child(text("Toggle me").absolute(x: 40, y: 60))
            }
        }
        func normalized(_ frame: RenderFrame) -> [RenderInstance] {
            // Shelf placement alone depends on earlier zoom levels.
            frame.instances.map { item in
                var copy = item
                if item.params.y == KIND_GLYPH && item.radii.w == 0 {
                    copy.uv.x = 0
                    copy.uv.y = 0
                }
                return copy
            }
        }
        let zoom = Live<Float>(1), rt = make(.none, zoom)
        _ = rt.renderFrame(at: 0)
        zoom.set(0.5)
        _ = rt.renderFrame(at: 0.016)
        for (i, mode) in [ScreenScale.all, .strokes, .text, .none].enumerated() {
            let t = 0.03 + Double(i) * 0.55
            rt.update(at: t) { value, _ in value = mode }
            _ = rt.renderFrame(at: t + 0.25)
            let cached = normalized(rt.renderFrame(at: t + 0.5))
            let fresh = make(mode, Live(0.5))
            _ = fresh.renderFrame(at: 0)
            let uncached = normalized(fresh.renderFrame(at: 0.25))
            let equal = cached == uncached
            #expect(equal, "paint reuse carried over a previous scale mode for \(mode)")
        }
    }
}
