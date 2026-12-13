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

    @Test(arguments: [1, 1.25, 1.5, 1.8125] as [Float], [false, true])
    func pinnedSuffixKeepsExactRectangles(scale: Float, nested: Bool) throws {
        for image in [false, true] {
            let pixels = checker()
            let rt = Runtime(state: false, viewport: Vec2(400, 600), pixelScale: scale) { open, _ in
                let fold: El<Bool> = col().wFull().foldGlide(spring).key("fold")
                    .child(el().h(open ? 88 : 32))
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
}
