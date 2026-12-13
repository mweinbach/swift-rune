import Testing
@testable import Rune

@Suite("Line layout integration")
@MainActor
struct LineOverflowParityTests {
    private let style = TextStyle(size: 14, lineHeight: 20, family: .monospace, wrap: .wrap, wrapAnywhere: true)

    @Test("A long nowrap line scrolls and remains painted, editable and hittable outside the prose box")
    func wideLine() throws {
        struct Model { var field: TextEdit }
        let prefix = "Prose before a code sample.\n"
        let wide = String(repeating: "0123456789", count: 10)
        let end = prefix.utf8.count + wide.utf8.count
        var model = Model(field: TextEdit(prefix + wide + "\nMore wrapping prose afterwards."))
        model.field.setCursor(utf8Offset: prefix.utf8.count, extendSelection: false)
        let font = style
        let runtime = Runtime(state: model, viewport: Vec2(240, 160), pixelScale: 1) { _, _ in
            col().sizeFull().child(
                col().key("vp").size(200, 120).scrollXY().scrollMargin(8).child(
                    textInput(key: "field", \Model.field).font(font).w(200).px(8).autofocus()
                        .lineLayouts([LineLayout(), LineLayout(nowrap: true)]).color(.white)
                )
            )
        }
        runtime.setKeyPlatform(.linux)
        _ = runtime.frame(at: 0)
        let vp = try #require(runtime.element(byKey: "vp"))
        #expect((runtime.scrollMaxExtents[vp.path]?.x ?? 0) > 250)
        _ = runtime.keyDown(KeyEvent(key: .end), at: 0.01)
        let scene = runtime.frame(at: 0.02)
        #expect(runtime.state.field.cursor == end)
        #expect(runtime.scrollOffset(forKey: "vp").x > 220)
        let caret = try #require(runtime.element(byKey: "field")?.caret)
        #expect(caret[0] >= vp.rect[0] - 1 && caret[0] + caret[2] <= vp.rect[0] + vp.rect[2] + 2)
        let visible = scene.primitives.filter { $0.kind == .glyph && $0.rect.x > 0 && $0.rect.x < 200 }
        #expect(visible.count > 8)
        let frame = runtime.renderFrame(at: 0.03)
        let glyphs = frame.instances.filter { $0.params.y == KIND_GLYPH && $0.rect.x > 0 && $0.rect.x < 200 }
        #expect(glyphs.count > 8)
        let point = Vec2(caret[0] - 32, caret[1] + caret[3] * 0.5)
        runtime.pointerDown(at: point, at: 0.04)
        runtime.pointerUp(at: point, at: 0.05)
        #expect(runtime.state.field.cursor > end - 18 && runtime.state.field.cursor < end)
    }

    @Test("Updating continuation geometry invalidates the retained layout and then settles")
    func updateGeometry() throws {
        let font = style
        let runtime = Runtime(state: Float(0), viewport: Vec2(160, 220), pixelScale: 1) { x, _ in
            text(String(repeating: "w", count: 70)).font(font).key("text").w(140)
                .lineLayouts([LineLayout(wrapX: x)])
        }
        _ = runtime.frame(at: 0)
        let id = try #require(runtime.flatNodes.first?.nodeId)
        let before = try #require(runtime.nodeTextLayouts[id]?.box)
        #expect(before.shaped.lineOriginXPt(at: 1) == 0)
        runtime.update(at: 0.01) { x, tx in x = 42; tx.instant() }
        _ = runtime.frame(at: 0.02)
        let after = try #require(runtime.nodeTextLayouts[id]?.box)
        #expect(after.shaped.lineOriginXPt(at: 1) == 42)
        #expect(before.shaped.lineOriginXPt(at: 1) == 0)
    }
}
