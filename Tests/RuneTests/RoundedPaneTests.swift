import Testing
@testable import Rune

@Suite("Rounded pane paint isolation")
struct RoundedPaneTests {
    private typealias Box = El<Void>

    @Test func raisedBranchesReuseAncestorScratchAndLeaveItEmptyAfterPaint() {
        let fill = Live<Color>(.white)
        let rt = Runtime(state: (), viewport: Vec2(120, 120), pixelScale: 1) { _, _ in
            col().size(120, 120).clipRounded(8).child(col().size(100, 100)
                .child(col().size(80, 80).child(el().key("raised").size(40, 40).liveFill(fill.binding).raise())))
        }
        _ = rt.renderFrame(at: 0)
        let capacity = rt.orderAboveScratch.capacity
        #expect(capacity > 0 && rt.orderAboveScratch.isEmpty)
        for i in 0..<5 {
            fill.set(i.isMultiple(of: 2) ? .black : .white)
            _ = rt.renderFrame(at: Double(i + 1) / 60)
            #expect(rt.orderAboveScratch.capacity == capacity && rt.orderAboveScratch.isEmpty)
        }
    }

    private func render(_ view: Box, size: Vec2 = Vec2(240, 200), scale: Float = 1) -> RenderFrame {
        Runtime(state: (), viewport: size, pixelScale: scale) { _, _ in view }.renderFrame(at: 0)
    }

    private func layers(_ frame: RenderFrame) -> Int {
        frame.instances.lazy.filter { $0.params.y == KIND_LAYER }.count
    }

    private func directFill(_ frame: RenderFrame, radii: SIMD4<Float>, clip: SIMD4<Float>? = nil,
                            sourceLocation: SourceLocation = #_sourceLocation) throws {
        #expect(layers(frame) == 0, sourceLocation: sourceLocation)
        let fill = try #require(frame.instances.first { $0.params.y == KIND_RECT }, sourceLocation: sourceLocation)
        if let clip { #expect(fill.clip == clip, sourceLocation: sourceLocation) }
        #expect(unpackClipRadii(fill.fade.w) == radii, sourceLocation: sourceLocation)
    }

    @Test func scrollAndSidebarCutsUsePhysicalCornerExtents() throws {
        let pane: Box = el().size(240, 200).clipRounded(16)
        func scroll(_ w: Float, _ h: Float) -> Box {
            col().size(w, h).scroll(ScrollSpec()).child(el().size(w, 400).bg(.white))
        }
        try directFill(render(pane.child(scroll(228, 188).absolute(x: 6, y: 6))),
                       radii: .zero, clip: [6, 6, 234, 194])
        for continuous in [false, true] {
            let frame = render(col().size(240, 200).continuousCorners(continuous).clipRounded(16)
                .child(el().size(240, 48)).child(scroll(240, 152)))
            let bottom: Float = continuous ? -16 : 16
            try directFill(frame, radii: [0, 0, bottom, bottom], clip: [0, 48, 240, 200])
        }
        try directFill(render(row().size(240, 200).clipRounded(16)
            .child(col().size(100, 200).clipSoft(0).child(el().size(100, 200).bg(.white)))),
                       radii: [16, 0, 0, 16])
        try directFill(render(el().size(100, 100).clipCorners(tl: 12, tr: 0, br: 12, bl: 0)
            .child(el().absolute(x: 12, y: 0).size(88, 88).clipSoft(0)
                .child(el().size(88, 88).bg(.white)))), radii: .zero)
        let crossed = render(pane.child(scroll(240, 194).absolute(x: 0, y: 6)))
        #expect(layers(crossed) >= 1)
        let wide = render(pane.continuousCorners().child(el().absolute(x: 0, y: 20)
            .size(240, 180).clipSoft(0).child(el().size(240, 180).bg(.white))))
        #expect(layers(wide) >= 1)
    }

    @Test func nestedClipsSkipLayersOnlyWhenTheInnerShapeFits() throws {
        let pane: Box = el().size(240, 200).clipRounded(16)
        func box(_ x: Float, _ y: Float, _ w: Float, _ h: Float, _ r: Float) -> Box {
            el().absolute(x: x, y: y).size(w, h).clipRounded(r)
                .child(el().size(w, h).bg(.white))
        }
        try directFill(render(pane.child(box(16, 60, 208, 44, 8))),
                       radii: .init(repeating: 8), clip: [16, 60, 224, 104])
        #expect(layers(render(pane.child(box(4, 4, 232, 192, 12)))) == 0)
        #expect(layers(render(pane.clipRounded(12).child(box(4, 4, 232, 36, 18)))) == 0)
        let top: Box = el().size(240, 48).clipCorners(tl: 16, tr: 16, br: 8, bl: 8)
            .child(el().size(240, 48).bg(.white))
        #expect(layers(render(pane.child(top))) == 0)
        try directFill(render(pane.child(box(20, 60, 200, 60, 0))), radii: .zero)
        try directFill(render(col().size(240, 200).clipRounded(16).child(el().size(240, 48))
            .child(el().size(240, 152).scroll(ScrollSpec()).child(box(16, 80, 208, 140, 8)))),
                       radii: [8, 8, 0, 0])
        try directFill(render(pane.continuousCorners().child(box(20, 60, 200, 60, 8))),
                       radii: .init(repeating: 8))
        #expect(layers(render(pane.child(box(4, 4, 232, 192, 2)))) >= 1)
        let crossing = render(el().child(el().absolute(x: 8, y: 8).size(48, 32).clipRounded(16)
            .child(box(14, -8, 40, 48, 10))))
        #expect(layers(crossing) >= 1)
        let complementary = render(el().size(80, 56).clipCorners(tl: 16, tr: 16, br: 0, bl: 0)
            .child(el().size(80, 56).clipCorners(tl: 0, tr: 0, br: 16, bl: 16)
                .child(el().size(80, 56).bg(.white))))
        #expect(layers(complementary) >= 1)
    }

    private struct Field { var value = TextEdit("MMMMMMMMMMMMMMMMMMMM") }

    @Test func truncatedLabelsAndSingleLineFieldsClearOfCornersKeepDirectGlyphs() throws {
        func label(_ origin: Float, _ radius: Float) -> RenderFrame {
            render(el().size(120, 84).clipRounded(radius).bg(.black)
                .child(text("MMMMMMMM").font(TextStyle(size: 20, weight: 400)).color(.white)
                    .absolute(x: origin, y: origin).size(4, 24).truncate()), size: Vec2(120, 84))
        }
        let clear = label(30, 12)
        try directFill(clear, radii: .init(repeating: 12))
        for glyph in clear.instances where glyph.params.y == KIND_GLYPH { #expect(glyph.fade.w == 0) }
        let corner = label(2, 16)
        if corner.instances.contains(where: { $0.params.y == KIND_GLYPH }) { #expect(layers(corner) >= 1) }
        let continuous = render(el().size(160, 80).continuousCorners().clipRounded(16)
            .child(text("MMMMMMMMMMMMMMMMMMMM").font(TextStyle(size: 12, weight: 400)).color(.white)
                .absolute(x: 14, y: 24).size(120, 20).truncateFade()), size: Vec2(160, 80))
        #expect(layers(continuous) == 0)
        func field(_ value: String, _ mask: Vec2, _ radius: Float, _ x: Float, _ y: Float,
                   _ w: Float, _ h: Float, _ font: Float) -> RenderFrame {
            let rt = Runtime(state: Field(value: TextEdit(value)), viewport: mask, pixelScale: 1) { _, _ in
                el().size(mask.x, mask.y).clipRounded(radius).child(
                    textInput(key: "field", \Field.value).font(TextStyle(size: font, weight: font == 28 ? 700 : 400))
                        .singleLine().placeholder("MMMMMMMMMMMMMMMMMMMM", color: .white)
                        .absolute(x: x, y: y).size(w, h))
            }
            return rt.renderFrame(at: 0)
        }
        let long = "MMMMMMMMMMMMMMMMMMMM"
        for value in [long, "hi", ""] {
            let frame = field(value, Vec2(160, 80), 12, 20, 28, 80, 24, 14)
            #expect(layers(frame) == 0)
            for glyph in frame.instances where glyph.params.y == KIND_GLYPH {
                if glyph.clip == [0, 0, 160, 80] {
                    #expect(unpackClipRadii(glyph.fade.w) == .init(repeating: 12))
                } else {
                    #expect(glyph.fade.w == 0)
                }
            }
        }
        let flush = field(long, Vec2(120, 32), 12, 0, 0, 120, 32, 14)
        #expect(layers(flush) == 0)
        for glyph in flush.instances where glyph.params.y == KIND_GLYPH {
            #expect(unpackClipRadii(glyph.fade.w) == .init(repeating: 12))
        }
        let crossing = field(long, Vec2(80, 40), 20, 8, 0, 64, 40, 28)
        if crossing.instances.contains(where: { $0.params.y == KIND_GLYPH }) { #expect(layers(crossing) >= 1) }
    }

    @Test func formWindowUsesDirectRowsAtOneAndTwoTimesScale() {
        for scale: Float in [1, 2] {
            let state = Field(value: TextEdit("long-form-field-value-that-overflows"))
            let rt = Runtime(state: state, viewport: Vec2(420, 420), pixelScale: scale) { _, _ in
                var list: El<Field> = col().wFull().px(16).py(12).gap(8)
                let style = TextStyle(size: 12, weight: 400)
                for i in 0..<12 {
                    let card: El<Field> = row().size(388, 40).px(10).py(4).gap(6).clipRounded(8)
                        .bg(Color(r: 0.14, g: 0.16, b: 0.2))
                        .child(el().size(20, 16).clipRounded(6).bg(.white))
                        .child(text("Very long setting row label #\(i) that truncates").font(style).w(120).truncate())
                        .child(text("Overflowing fade badge text #\(i)").font(style).w(60).truncateFade())
                        .child(textInput(key: "field-\(i)", \Field.value).font(style).singleLine().size(80, 20))
                    list = list.child(card)
                }
                return col().size(420, 420).clipRounded(16)
                    .child(el().size(420, 44).bg(Color(r: 0.1, g: 0.11, b: 0.14)))
                    .child(col().size(420, 376).scroll(ScrollSpec()).child(list))
            }
            #expect(layers(rt.renderFrame(at: 0)) == 0)
        }
    }

    @Test func emptyFractionalClipsEmitNeitherIsolatedLayersNorDraws() {
        let red: Box = el().size(40, 40).bg(Color(r: 1, g: 0, b: 0))
        let zero: Box = el().absolute(x: 10.4, y: 20.4).size(0, 0)
        let pane: Box = el().size(120, 120)
            .child(zero.clipSoft(0).child(red).child(red.opacity(0.5)).child(red.clipRounded(8))
                .child(red.rotate(0.4)).child(red.cache()))
            .child(zero.clipRounded(8).child(red))
        for scale: Float in [1, 1.5] {
            let frame = render(pane, size: Vec2(120, 120), scale: scale)
            #expect(layers(frame) == 0)
            #expect(!frame.instances.contains { $0.params.y == KIND_RECT })
        }
    }

    @Test func overflowingLeafDecorationsUseTheGlyphClipAndKeepTheBoxIntact() throws {
        let label = "Text can keep painting well past this narrow cell"
        let range = 0..<label.utf8.count
        let rt = Runtime(state: (), viewport: Vec2(190, 72), pixelScale: 1) { _, _ in
            el().size(190, 72).child(
                text(label).absolute(x: 14, y: 16).size(68, 20).bg(.black).truncateFade()
                    .strike(range, .white)
                    .textHighlights([TextHighlight(range, bg: .white)])
            )
        }
        let frame = rt.renderFrame(at: 0)
        let glyph = try #require(frame.instances.first { $0.params.y == KIND_GLYPH })
        #expect(glyph.clip.x == 14 && glyph.clip.z == 82)
        #expect(unpackFade(glyph.fade).width.z > 0)
        let rectangles = frame.instances.filter { $0.params.y == KIND_RECT }
        let ink = rectangles.filter { $0.fill.x > 0.9 }
        #expect(ink.count >= 2)
        #expect(ink.allSatisfy { $0.clip == glyph.clip && $0.fade == glyph.fade })
        #expect(rectangles.contains { $0.fill.x == 0 && $0.fill.w > 0.9 && $0.fade == .zero })

        let scene = rt.frame(at: 0)
        let ref = try #require(scene.primitives.first { $0.kind == .glyph })
        let highlights = scene.primitives.filter { $0.kind == .roundedRect && $0.fill.x > 0.9 }
        #expect(highlights.count >= 2)
        #expect(highlights.allSatisfy { $0.clip == ref.clip && $0.fade == ref.fade && $0.fadeOrigin == ref.fadeOrigin })
    }

    @Test func aParentCutCannotChangeTheLengthOfTheOwnFade() {
        let leaf: Box = text("The text does not fit").font(TextStyle(size: 14)).truncateFadeWidth(3)
        let shaped = TextSystem().shape(text: "The text does not fit", style: leaf.textStyle,
                                        maxWidth: nil, pixelScale: 1, emitGlyphs: false)
        let result = ElDisplayResolver.truncateFadeParams(el: leaf, shaped: shaped,
            innerW: 80, innerH: 24, layoutInnerW: 80, layoutInnerH: 24, scaleVec: Vec2(1, 1),
            pxScale: 1, textOriginX: 0, textOriginY: 0, baseClipPx: SIMD4(60, 0, 20, 24))
        #expect(result.isTruncated)
        #expect(result.glyphFadeLTRB.z == 42)
        #expect(result.refFadeOrigin.x == 80)
    }
}
