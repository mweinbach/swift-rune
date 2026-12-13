import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("Full-width UTF-8 line fills", .serialized)
struct LineFillTests {
    private let blue = Color.srgb(0, 0, 1)
    private let red = Color.srgb(1, 0, 0)

    private func backgrounds(_ frame: RenderFrame) -> [RenderInstance] {
        frame.instances.filter { $0.params.y == KIND_RECT && $0.fill.x < 0.01 && $0.fill.z > 0.99 }
    }

    private func bars(_ frame: RenderFrame) -> [RenderInstance] {
        frame.instances.filter { $0.params.y == KIND_RECT && $0.fill.x > 0.99 && $0.fill.z < 0.01 }
    }

    private func glyphRects(_ frame: RenderFrame) -> [SIMD4<Float>] {
        frame.instances.filter { $0.params.y == KIND_GLYPH }.map(\.rect)
    }

    private struct Field {
        var edit: TextEdit
        var width: Float = 320
        var fills: [LineFill] = []
        var secure = false
    }

    private func makeField(_ state: Field, scale: Float = 1) -> Runtime<Field> {
        Runtime(state: state, viewport: Vec2(380, 320), pixelScale: scale) { model, _ in
            col().p(10).child(
                textInput(key: "field", \Field.edit).singleLine(false)
                    .font(TextStyle(size: 14).lh(20)).wrap().w(model.width).h(300).p(8)
                    .lineFills(model.fills).secure(model.secure)
            )
        }
    }

    @Test func mergedBackgroundAndWrappedLeftBarArePaintOnly() throws {
        let prefix = "intro\n"
        let code = "source\nlet x = 1;\n\nlet y = 2;\nend"
        let quote = "\n> quoted note that wraps across lines when narrow"
        let doc = prefix + code + quote
        let lo = prefix.utf8.count, hi = lo + code.utf8.count
        var field = Field(edit: TextEdit(doc))
        let plain = makeField(field)
        let clear = plain.renderFrame(at: 0)
        #expect(backgrounds(clear).isEmpty && bars(clear).isEmpty)
        field.fills = [.new(lo, hi).bg(blue).radius(8), .new(hi + 1, doc.utf8.count).leftBar(3, red)]
        let decorated = makeField(field)
        let frame = decorated.renderFrame(at: 0)
        let bg = try #require(backgrounds(frame).first)
        let bar = try #require(bars(frame).first)
        #expect(backgrounds(frame).count == 1 && bars(frame).count == 1)
        #expect(frame.instances.count == frame.marks.count)
        let firstGlyph = try #require(frame.instances.firstIndex { $0.params.y == KIND_GLYPH })
        #expect(frame.instances[..<firstGlyph].contains(bg))
        #expect(frame.instances[..<firstGlyph].contains(bar))
        #expect(abs(bg.rect.z - 304) < 1.5 && bg.radii.x == 8)
        #expect(bg.rect.w >= 90)
        #expect(abs(bg.rect.x - bar.rect.x) < 0.5 && bar.rect.z == 3)
        #expect(bar.rect.y >= bg.rect.y + bg.rect.w - 1)
        #expect(glyphRects(clear) == glyphRects(frame))
        #expect(decorated.accessibilityJSON() == plain.accessibilityJSON())
        field.width = 126
        let narrow = makeField(field).renderFrame(at: 0)
        let tall = try #require(bars(narrow).first)
        #expect(tall.rect.w > bar.rect.w + 15)
    }

    @Test func preeditProjectionPreservesOneContinuousBandAndHidesSecureValues() throws {
        for (caret, mapped) in [(0, 6..<11), (5, 3..<11)] {
            var edit = TextEdit("ab\nhello")
            edit.focused = true
            edit.setCaret(caret)
            edit.setPreedit("あ")
            let fill = LineFill.new(3, 8).bg(blue).outset(6, 1.5)
            let state = Field(edit: edit, fills: [fill])
            let rt = makeField(state)
            let frame = rt.renderFrame(at: 0)
            let projected = try #require(rt.flatNodes.first { $0.el.keyId == "field" }?.el._cold?.lineFills)
            #expect(projected.count == 1)
            #expect(projected[0].range == mapped)
            #expect(projected[0].outsetX == 6 && projected[0].outsetY == 1.5)
            #expect(backgrounds(frame).count == 1)

            var hidden = state
            hidden.secure = true
            let secret = makeField(hidden)
            #expect(backgrounds(secret.renderFrame(at: 0)).isEmpty)
            #expect(secret.flatNodes.allSatisfy { $0.el._cold?.lineFills == nil })
        }
        let empty = makeField(Field(edit: TextEdit(""), fills: [.new(0, 9).bg(blue)]))
        #expect(backgrounds(empty.renderFrame(at: 0)).isEmpty)
    }

    @Test func metricsAreCanonicalAndIndependent() {
        let base = LineFill.new(2, 10).bg(blue).leftBar(2, red)
        #expect(base.radius == 6 && base.range == 2..<10)
        for bad: Float in [-0.0, -1, -100, .nan, .infinity, -.infinity] {
            let clamped = base.outset(bad, bad)
            #expect(clamped == base && clamped.hashValue == base.hashValue)
            #expect(clamped.outsetX.bitPattern == 0 && clamped.outsetY.bitPattern == 0)
            #expect(base.outset(6, 2).outsetX(bad) == base.outset(0, 2))
            #expect(base.outset(6, 2).outsetY(bad) == base.outset(6, 0))
            #expect(base.radius(bad).radius.bitPattern == 0)
            #expect(base.leftBar(bad, red).leftBarColor == nil)
        }
        #expect(base.outset(6, 1.5) == base.outsetX(6).outsetY(1.5))
        let plain: El<Void> = text("x").lineFill(.new(0, 1)).lineFill(.new(4, 2).bg(blue))
        #expect(plain._cold?.lineFills == nil)
        #expect(plain.textPaintBleedPt == 0 && plain.lineFillOutsetPt == 0)
    }

    @Test func visualOutsetsPreserveGlyphsAndLeftEdgeInBothDirections() throws {
        for scale: Float in [1, 2] {
            for body in ["αβ\nsecond line", "שלום עולם\nשורה שנייה"] {
                func make(_ x: Float, _ y: Float) -> Runtime<Void> {
                    Runtime(state: (), viewport: Vec2(320, 120), pixelScale: scale) { _, _ in
                        col().p(20).child(text(body).key("body")
                            .font(TextStyle(size: 14).lh(20)).w(240).wrap()
                            .lineFill(.new(0, body.utf8.count).bg(blue).leftBar(2, red).outset(x, y)))
                    }
                }
                let a = make(0, 0).renderFrame(at: 0)
                let b = make(6, 1.5).renderFrame(at: 0)
                #expect(!glyphRects(a).isEmpty && glyphRects(a) == glyphRects(b))
                let bg0 = try #require(backgrounds(a).first)
                let bg1 = try #require(backgrounds(b).first)
                let bar0 = try #require(bars(a).first)
                let bar1 = try #require(bars(b).first)
                #expect(bg0.rect.w >= 35 * scale)
                #expect(bg1.rect == bg0.rect + SIMD4<Float>(-6,-1.5,12,3) * scale)
                #expect(bar1.rect.x == bg1.rect.x)
                #expect(bar1.rect == bar0.rect + SIMD4<Float>(-6,-1.5,0,3) * scale)
            }
        }
    }

    @Test func lineFillReachesPastViewportAndMatchesReference() throws {
        let runtime = Runtime(state: (), viewport: Vec2(200, 100), pixelScale: 1) { _, _ in
            col().child(text("below").key("edge").font(TextStyle(size: 14).lh(20))
                .w(120).h(20).offset(0, 108).lineFill(.new(0, 5).bg(blue).outsetY(16)))
        }
        let bg = try #require(backgrounds(runtime.renderFrame(at: 0)).first)
        #expect(bg.rect.y < 100 && bg.rect.y >= 90)
        let el = try #require(runtime.flatNodes.first { $0.el.keyId == "edge" }?.el)
        #expect(el.textPaintBleedPt == 16 && el.lineFillOutsetPt == 16)
        let ref = runtime.frame(at: 0).primitives
        let reference = try #require(ref.first { $0.fill.x < 0.01 && $0.fill.z > 0.99 })
        #expect(reference.rect == bg.rect)
    }

    @Test func snapshotsUseByteRangesAndOneMergedBlock() throws {
        let runtime = Runtime(state: (), viewport: Vec2(300, 150), pixelScale: 2) { _, _ in
            col().p(20).child(text("😂abc\nx\ny").key("label").w(220).wrap().font(TextStyle(size: 14).lh(20))
                .lineFill(.new(8, 11).bg(blue).outsetX(3).leftBar(2, red)))
        }
        let snap = runtime.frameSnapshot(at: 0).snapshot
        let bands: [PaintFill] = snap.commands.compactMap {
            if case .fill(let fill) = $0, fill.role == "line_fill" { return fill }
            return nil
        }
        try #require(bands.count == 2)
        #expect(bands[0].shape.rect == SIMD4<Float>(17, 40, 226, 40))
        #expect(bands[1].shape.rect == SIMD4<Float>(17, 42, 2, 36))
    }
}
