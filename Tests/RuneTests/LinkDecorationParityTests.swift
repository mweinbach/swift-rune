import Testing
@testable import Rune

@Suite("Shared text link effects for reference, GPU and snapshots")
struct LinkDecorationParityTests {
    private let rest = Color.srgb(0.15, 0.2, 0.35)
    private let code = Color.srgb(0.55, 0.35, 0.2)
    private let hover = Color.srgb(1, 0, 0)
    private let focus = Color.srgb(0, 1, 0)
    private let border = Color.srgb(0, 0, 1)

    @Test func splitRingAndIsolatedCodeUseDifferentHoverPaths() throws {
        let engine = TextSystem()
        let spans = [
            TextSpan("aa ", background: rest, pad: 3),
            TextSpan("middle", background: rest, weight: 600, pad: 3),
            TextSpan(" zz", background: rest, pad: 3),
            TextSpan("  and  pre "),
            TextSpan("code", background: code, monospace: true, pad: 2),
            TextSpan(" post"),
        ]
        let text = spans.map(\.text).joined()
        let base = engine.shape(text: text, spans: spans, style: TextStyle(size: 14),
                                maxWidth: nil, pixelScale: 2)
        let rings: [LinkDecorations.Ring] = [(3..<9, focus, 2), (3..<9, border, 1)]
        func effect(_ range: Range<Int>, _ color: Color, withRing: Bool = false) -> LinkDecorations.Effect {
            let paint = LinkPaint().bg(color)
            return .init(range: range, boxes: engine.selectionRects(in: base, utf8Range: range, pixelScale: 2),
                         paint: withRing ? paint.ring(border) : paint, underline: color)
        }
        var first = base
        var links = LinkDecorations()
        links.effects = [effect(0..<12, hover)]
        links.apply(to: &first, spans: spans, spanRings: rings, engine: engine, pixelScale: 2)
        let backgrounds = first.backgrounds.map { $0.1 }
        #expect(backgrounds == [hover, hover, hover, code])
        #expect(links.rings == [1: TextRing(color: border, width: 1)])
        #expect(first.underlineColors.allSatisfy { $0 == hover })
        #expect(!first.underlines.isEmpty)

        var second = base
        var combo = LinkDecorations()
        let range = 19..<text.utf8.count
        combo.effects = [effect(0..<12, hover), effect(range, hover), effect(range, focus, withRing: true)]
        combo.apply(to: &second, spans: spans, spanRings: rings, engine: engine, pixelScale: 2)
        let paints = second.backgrounds.map { $0.1 }
        #expect(paints == [hover, hover, hover, code, focus])
        #expect(combo.rings == [1: TextRing(color: border, width: 1), 4: TextRing(color: border, width: 1)])
        #expect(second.underlineColors.last == focus)
        #expect(base.backgrounds.map { $0.1 } == [rest, code])
        #expect(base.underlines.isEmpty)
    }

    @Test func repeatedEffectsRecolorEachBoxOnceAndShareTheLineEnd() throws {
        let engine = TextSystem()
        for count in [40, 80, 250] {
            let text = String(repeating: "ab ", count: count)
            var shape = engine.shape(text: text, style: TextStyle(size: 14), maxWidth: nil, pixelScale: 2)
            try #require(shape.lineCount == 1)
            let boxes = (0..<count).flatMap { index in
                engine.selectionRects(in: shape, utf8Range: index * 3..<(index * 3 + 2), pixelScale: 2)
            }
            try #require(boxes.count == count)
            var pass = LinkDecorations()
            for color in [hover, focus] {
                pass.effects.append(.init(range: 0..<text.utf8.count, boxes: boxes, paint: LinkPaint().bg(color),
                                          underline: color))
            }
            pass.apply(to: &shape, spans: [], spanRings: [], engine: engine, pixelScale: 2)
            #expect(shape.backgrounds.count == count)
            #expect(shape.backgrounds.allSatisfy { $0.1 == focus })
            #expect(shape.underlineColors == Array(repeating: focus, count: count))
            try #require(shape.underlines.count == count)
            let end = shape.lineInkAdvancePx(at: 0, scale: 2) / 2
            #expect(shape.underlineLineEndsPt == Array(repeating: end, count: count))
            for (i, box) in boxes.enumerated() {
                #expect(shape.underlines[i].x == box.x && shape.underlines[i].z == box.z)
                #expect(shape.underlines[i].y == shape.lineBaselinesPx[0] / 2 + 2)
            }
            #if DEBUG
            #expect(pass.lineEndReads == 1)
            #expect(pass.backgroundVisits < count * 16)
            #expect(pass.underlineVisits < count * 16)
            #endif
        }
    }

    @Test func noBackgroundMeansNoRestingRingAndTruncationHidesExcisedRings() {
        let rt = Runtime(state: (), viewport: Vec2(150, 60), pixelScale: 1) { _, _ in
            col().child(rich([
                TextSpan("plain text and a long middle"), TextSpan("hidden", background: rest, pad: 2)
            ]).size(75, 30).font(TextStyle(size: 14)).ellipsis()
                .spanRing(0..<5, hover).spanRing(28..<34, border))
        }
        let scene = rt.frame(at: 0)
        #expect(!scene.primitives.contains { $0.params.x > 0 && $0.border.w > 0 })
        let frame = rt.renderFrame(at: 0)
        #expect(!frame.instances.contains { $0.params.y == KIND_RECT && $0.params.x > 0 && $0.border.w > 0 })
    }

    @Test func restingAndActiveRingsShareThePaintedBoxOnEveryPath() throws {
        let rt = Runtime(state: (), viewport: Vec2(240, 75), pixelScale: 1) { _, _ in
            col().child(rich([TextSpan("open", background: rest, pad: 3),
                              TextSpan(" item", background: rest, weight: 640, pad: 3)])
                .spanRing(0..<9, border)
                .link(TextLink(0..<9, id: "go").hover(LinkPaint().bg(hover).ring(focus, width: 2)))
                .onLink { _, _ in })
        }
        rt.setSrgbBlend(false)
        let first = rt.frame(at: 0)
        let ring = try #require(first.primitives.first { $0.kind == .roundedRect && $0.params.x > 0 })
        #expect(ring.border == border.simd4(srgb: false))
        #expect(ring.fill == rest.simd4(srgb: false))
        let hit = try #require(rt.element(byKey: "go")).rect
        rt.pointerMove(to: Vec2(hit[0] + hit[2] / 2, hit[1] + hit[3] / 2), at: 0.01)
        let second = rt.frame(at: 0.02)
        let painted = second.primitives.filter { $0.kind == .roundedRect && $0.params.x > 0 }
        try #require(painted.count == 1)
        #expect(painted[0].fill == hover.simd4(srgb: false) && painted[0].border == focus.simd4(srgb: false))
        #expect(painted[0].rect == ring.rect && painted[0].params.x == 2)
        let gpu = rt.renderFrame(at: 0.03)
        let native = gpu.instances.filter { $0.params.y == KIND_RECT && $0.params.x > 0 }
        try #require(native.count == 1)
        #expect(native[0].params.x == 2 && native[0].fill.x == 1 && native[0].border.y == 1)
        let commands = rt.frameSnapshot(at: 0.04).snapshot.commands
        let fills: [PaintFill] = commands.compactMap {
            if case .fill(let fill) = $0, fill.role == "span_background" { return fill }
            return nil
        }
        let borders: [PaintBorder] = commands.compactMap {
            if case .border(let border) = $0 { return border }
            return nil
        }
        try #require(fills.count == 1 && borders.count == 1)
        #expect(fills[0].shape == borders[0].shape)
        #expect(borders[0].widths == SIMD4<Float>(repeating: 2))
    }
}
