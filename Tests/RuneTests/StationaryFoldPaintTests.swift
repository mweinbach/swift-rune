// crates/rune/tests/stationary_fold_paint_stability.rs
import Testing
import RuneMotion
@testable import Rune

@Suite("Stationary text and image paint in folding content")
struct StationaryFoldPaintTests {
    private let spring = Spring(duration: 0.2, bounce: 0)

    @Test(arguments: [1, 1.25, 1.5, 1.75, 1.8125, 2] as [Float])
    func detachedStickyHeaderKeepsItsGlyphTops(_ scale: Float) throws {
        for hz in scale == 1.5 ? [60.0, 120.0] : [60.0] {
            let depth: Float = scale == 1.25 ? 500.5 : scale == 1.8125 ? 300 : 300.37
            let rt = Runtime(state: true, viewport: Vec2(400, 820), pixelScale: scale) { open, _ in
                let header: El<Bool> = row().key("hdr").wFull().h(28).centerY().stickyTop(0).child(text("Held"))
                let fold: El<Bool> = col().key("fold").wFull().foldGlide(spring)
                    .child(header).child(el().h(open ? 1600 : 0))
                let rows: El<Bool> = col().wFull().growth()
                    .child(el().key("before").h(65)).child(fold).child(el().key("after").h(1300))
                return col().sizeFull().pt(54)
                    .child(col().key("v").size(400, 658).scrollY(stickBottom: true).child(rows))
            }
            func tops(at time: Double) -> [Float] {
                rt.renderFrame(at: time).instances.filter { $0.params.y == KIND_GLYPH }.map(\.rect.y)
            }
            for i in 0...60 { _ = tops(at: Double(i) / 60) }
            rt.update { _, tx in tx.scrollToInstant("v", x: 0, y: depth) }
            for i in 1..<20 { _ = tops(at: 1 + Double(i) / 60) }
            var time = 1 + 20.0 / 60
            let before = tops(at: time)
            try #require(!before.isEmpty)
            try #require(rt.element(byKey: "hdr")?.rect[1] == 54)
            try #require(rt.scrollAtBottom(forKey: "v") == false)
            for open in [false, true] {
                rt.update { value, tx in value = open; tx.keepOnScreen("hdr"); tx.animated() }
                for i in 0..<(hz > 90 ? 120 : 70) {
                    if i != 0 { time += 1 / hz }
                    let current = tops(at: time)
                    try #require(rt.scrollAtBottom(forKey: "v") == false)
                    try #require(rt.element(byKey: "hdr")?.rect[1] == 54)
                    try #require(current == before, "hz=\(hz), open=\(open), frame=\(i)")
                }
            }
        }
    }

    private func checker() -> Pixels {
        let pixels = Pixels()
        let redGreen: [UInt8] = [255, 0, 0, 255, 0, 255, 0, 255]
        pixels.set(width: 24, height: 16, rgba: Array(Array(repeating: redGreen, count: 192).joined()))
        return pixels
    }

    private func imageLabel<State>(_ pixels: Pixels) -> El<State> {
        text("Prefix = img").inlineImage(9..<12, .init(pixels: pixels, width: 24, ascent: 13.25, descent: 2.75))
    }

    private func suffixPage(scale: Float, nested: Bool, image: Bool, delta: Float) -> Runtime<Bool> {
        let pixels = checker()
        return Runtime(state: false, viewport: Vec2(400, 600), pixelScale: scale) { open, _ in
            let fold: El<Bool> = col().wFull().foldGlide(spring).key("fold")
                .child(el().h(open ? 32 + delta : 32))
            let label: El<Bool> = image ? imageLabel(pixels) : row().wFull().h(28).centerY().child(text("Held"))
            let suffix: El<Bool> = col().wFull().key("suffix").h(96).child(label)
            var rows: El<Bool> = col().wFull().growth().child(el().key("history").h(1600))
            if nested {
                rows.pushChild(col().wFull().foldGlide(spring).key("group")
                    .child(col().wFull().growth().child(fold).child(suffix)))
            } else {
                rows.pushChild(fold)
                rows.pushChild(suffix)
            }
            return col().key("v").sizeFull().scrollY(stickBottom: true).child(rows)
        }
    }

    @Test(arguments: [1, 1.25, 1.5, 1.8125] as [Float], [false, true])
    func pinnedSuffixKeepsExactRectangles(scale: Float, nested: Bool) throws {
        for image in [false, true] {
            let rt = suffixPage(scale: scale, nested: nested, image: image, delta: 56)
            func rects(_ t: Double) -> [SIMD4<Float>] {
                rt.renderFrame(at: t).instances.filter { $0.params.y == (image ? KIND_IMAGE : KIND_GLYPH) }.map(\.rect)
            }
            for i in 0..<60 { _ = rects(Double(i) / 60) }
            var t = 1.0
            let before = rects(t)
            try #require(!before.isEmpty)
            try #require(rt.scrollPinned(forKey: "v") == true)
            let y0 = try #require(rt.element(byKey: "suffix")?.rect[1])
            try #require(abs(y0 - 504) < 1e-3)
            if image {
                try #require(before.count == 1)
                try #require(before[0].x == before[0].x.rounded())
            }
            try #require(rects(t) == before)
            for open in [true, false] {
                rt.update { value, tx in value = open; tx.animated() }
                for i in 0...100 {
                    if i != 0 { t += 1.0 / 120 }
                    let sample = rects(t)
                    try #require(rt.scrollPinned(forKey: "v") == true)
                    let y = try #require(rt.element(byKey: "suffix")?.rect[1])
                    try #require(abs(y - y0) < 1e-3, "image=\(image), open=\(open), frame=\(i)")
                    try #require(sample == before, "image=\(image), open=\(open), frame=\(i)")
                }
            }
        }
    }

    @Test func horizontalScrollGlidesOnlyTheXOrigin() throws {
        let rt = Runtime(state: checker(), viewport: Vec2(300, 80), pixelScale: 1) { pixels, _ in
            col().key("strip").sizeFull().scrollX()
                .child(row().size(900, 80).pl(80).centerY().child(imageLabel(pixels)))
        }
        func position(_ t: Double) throws -> SIMD4<Float> {
            let images = rt.renderFrame(at: t).instances.filter { $0.params.y == KIND_IMAGE }
            try #require(images.count == 1)
            return images[0].rect
        }
        for i in 0..<30 { _ = rt.renderFrame(at: Double(i) / 60) }
        let initial = try position(0.5)
        #expect(initial.x == initial.x.rounded() && initial.y == initial.y.rounded())
        #expect(initial.z == 24 && initial.w == 16)
        rt.update { _, tx in tx.scrollTo("strip", x: 60, y: 0) }
        var fractional = false
        var previous = initial.x
        for i in 0..<180 {
            let sample = try position(0.5 + Double(i) / 120)
            try #require(sample.y == initial.y && sample.z == 24 && sample.w == 16)
            try #require(sample.x <= previous + 1e-3)
            if abs(sample.x - sample.x.rounded()) > 1e-3 { fractional = true }
            previous = sample.x
        }
        #expect(fractional)
        #expect(previous == initial.x - 60)
    }

    @Test func reversingAnActiveFoldKeepsTextAndImageAtRest() throws {
        let cases: [(Float, Bool, Float, Bool)] = [
            (1.8125, false, 56, false), (1.8125, false, 83, false),
            (1.8125, true, 83, false), (1.8125, false, 83, true),
            (1.8125, true, 83, true), (1.8, false, 56, true), (2, true, 164, true),
        ]
        for (scale, nested, delta, image) in cases {
            let rt = suffixPage(scale: scale, nested: nested, image: image, delta: delta)
            func rects(_ time: Double) -> [SIMD4<Float>] {
                let kind = image ? KIND_IMAGE : KIND_GLYPH
                return rt.renderFrame(at: time).instances.filter { $0.params.y == kind }.map(\.rect)
            }
            for index in 0..<60 { _ = rects(Double(index) / 60) }
            var time = 1.0
            let resting = rects(time)
            try #require(!resting.isEmpty)
            for tick in 0..<190 {
                if tick == 0 || tick == 12 || tick == 24 || tick == 108 {
                    rt.update { open, tx in open.toggle(); tx.animated() }
                } else {
                    time += 1.0 / 120
                }
                let drawn = rects(time)
                try #require(rt.scrollPinned(forKey: "v") == true)
                try #require(drawn == resting, "scale \(scale), nested \(nested), delta \(delta), image \(image), tick \(tick)")
            }
        }
    }

    @Test func emptyFoldKeepsFollowingTitleGlyphsAndClipsIdenticalToControl() throws {
        let scale: Float = 1.8125
        func make() -> Runtime<Bool> {
            let app = Runtime(state: false, viewport: Vec2(400, 600), pixelScale: scale) { open, _ in
                func line(_ label: String) -> El<Bool> {
                    row().h(28).centerY().child(text(label).font(TextStyle(size: 13, weight: 440).lh(16)))
                }
                var group: El<Bool> = col().wFull().child(line("Above"))
                if open { group.pushChild(col().key("detail").h(46)) }
                let rows: El<Bool> = col().key("rows").wFull()
                    .growth(GrowthSpec(spring: Spring(duration: 0.32, bounce: 0))).instantEntrances()
                    .child(el().h(1600))
                    .child(col().wFull().child(group).foldGlide(spring).foldFeather(0).key("change"))
                    .child(col().wFull().child(line("Held").key("title")).key("held"))
                    .child(el().h(68))
                return col().key("v").sizeFull().scrollY(stickBottom: true).child(rows)
            }
            for i in 0...100 { _ = app.renderFrame(at: Double(i) / 60) }
            return app
        }
        let active = make(), control = make()
        let y = try #require(active.element(byKey: "title")?.rect[1]) * scale
        func glyphs(_ rt: Runtime<Bool>, _ time: Double) -> [RenderInstance] {
            rt.renderFrame(at: time).instances.filter {
                let mid = $0.rect.y + $0.rect.w / 2
                return $0.params.y == KIND_GLYPH && y <= mid && mid < y + 28 * scale
            }
        }
        let start = 100.0 / 60
        try #require(glyphs(active, start).count == 4)
        active.update { open, tx in open = true; tx.animated() }
        for tick in 0..<75 {
            let now = start + Double(tick) / 120
            let a = glyphs(active, now), b = glyphs(control, now)
            try #require(active.scrollPinned(forKey: "v") == true)
            try #require(a.map(\.rect) == b.map(\.rect) && a.map(\.clip) == b.map(\.clip), "tick \(tick)")
        }
    }

    @Test(arguments: [Float(1.75), 1.8125])
    func offscreenGrowthDoesNotPerturbDetachedTrackpadMomentum(scale: Float) throws {
        func make() -> Runtime<Float> {
            let rt = Runtime(state: Float(20), viewport: Vec2(400, 600), pixelScale: scale) { height, _ in
                let label: El<Float> = row().key("label").h(28).centerY().child(text("Held"))
                let rows: El<Float> = col().wFull().growth()
                    .child(el().key("above").h(1600)).child(label)
                    .child(el().key("gap").h(420)).child(el().key("tail").h(height).streaming(true))
                return col().key("v").sizeFull().scrollY(stickBottom: true).child(rows)
            }
            rt.setTrackpadMomentum(true)
            for i in 0...75 { _ = rt.renderFrame(at: Double(i) / 60) }
            for i in 0..<4 {
                rt.wheelEvent(WheelEvent(dy: i == 0 ? 40 : 6, precise: true,
                                         phase: i == 0 ? .began : .changed, x: 165, y: 300), now: rt.currentTime)
                _ = rt.renderFrame(at: rt.currentTime + 1.0 / 60)
            }
            rt.wheelEvent(WheelEvent(precise: true, phase: .ended, x: 165, y: 300), now: rt.currentTime)
            return rt
        }
        let baseline = make(), growing = make()
        let lift = try #require(baseline.element(byKey: "label")?.rect[1])
        var fractional = false
        for tick in 0..<220 {
            if tick % 7 == 2 && tick < 120 {
                growing.update { h, tx in h += 34; tx.animated() }
                _ = baseline.renderFrame(at: baseline.currentTime)
                _ = growing.renderFrame(at: growing.currentTime)
            }
            let now = baseline.currentTime + 1.0 / 120
            let a = baseline.renderFrame(at: now).instances.filter { $0.params.y == KIND_GLYPH }.map(\.rect)
            let b = growing.renderFrame(at: now).instances.filter { $0.params.y == KIND_GLYPH }.map(\.rect)
            for app in [baseline, growing] {
                try #require(app.scrollPinned(forKey: "v") == false)
                let tail = try #require(app.element(byKey: "tail")?.rect[1])
                try #require(tail >= 600)
            }
            try #require(!a.isEmpty && a == b, "scale \(scale), tick \(tick)")
            if abs(a[0].y - a[0].y.rounded()) > 1e-3 { fractional = true }
        }
        let after = try #require(baseline.element(byKey: "label")?.rect[1])
        #expect(after > lift + 40)
        #expect(fractional)
    }
}
