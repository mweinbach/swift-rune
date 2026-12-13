import Testing
@testable import Rune

@Suite
struct TextAreaTrailingHitTests {
    private struct Form {
        var area = TextEdit("first\nβeta", multiline: true)
        var single = TextEdit("short")
    }

    @Test func defaultSingleLineRetainsHorizontalHitBelowBaseline() throws {
        let rt = Runtime(state: Form(area: TextEdit("short", multiline: true)), viewport: Vec2(200, 160)) { _, _ in
            col()
                .child(textInput(key: "plain", \Form.single).size(200, 80))
                .child(textInput(key: "area", \Form.area).size(200, 80))
        }
        _ = rt.frame(at: 0)
        let plain = try #require(rt.flatNodes.first { $0.key == "plain" })
        let area = try #require(rt.flatNodes.first { $0.key == "area" })
        let nearest = rt.inputHit(node: plain, windowPos: Vec2(1, 64), edit: rt.state.single, glyph: false)
        let trailing = rt.inputHit(node: area, windowPos: Vec2(1, 144), edit: rt.state.area, glyph: false)
        #expect(nearest.hit.utf8Offset == 0)
        #expect(trailing.hit.utf8Offset == 5)
    }

    @Test(arguments: [Float(1), Float(2)])
    func belowTheFinalLineAndLeadingPadding(_ scale: Float) throws {
        let rt = Runtime(state: Form(), viewport: Vec2(280, 230), pixelScale: scale) { _, _ in
            let font = TextStyle(size: 14, weight: 400).lh(20)
            return col()
                .child(el().key("box").role(.textInput).size(240, 112)
                    .child(textInput(key: "area", \Form.area).size(200, 90)
                        .font(font).absolute(x: 10, y: 8)))
                .child(textInput(key: "single", \Form.single).singleLine().size(200, 80).font(font))
        }
        _ = rt.frame(at: 0)
        let field = try #require(rt.flatNodes.first { $0.key == "area" })
        let single = try #require(rt.flatNodes.first { $0.key == "single" })
        let end = rt.state.area.text.utf8.count
        let below = rt.inputHit(node: field, windowPos: Vec2(12, 84), edit: rt.state.area, glyph: true)
        #expect(below.hit.utf8Offset == end)
        #expect(below.display == end)
        #expect(below.glyph == nil)
        let left = rt.inputHit(node: field, windowPos: Vec2(4, 104), edit: rt.state.area, glyph: false)
        #expect(left.hit.utf8Offset == 6)
        let flat = rt.inputHit(node: single, windowPos: Vec2(1, 184), edit: rt.state.single, glyph: false)
        #expect(flat.hit.utf8Offset == 0)
        let padding = Vec2(12, 108)
        rt.pointerDown(at: padding, at: 0.01)
        rt.pointerUp(at: padding, at: 0.02)
        _ = rt.frame(at: 0.03)
        #expect(rt.focusedKey == "area")
        #expect(rt.state.area.selectedUTF8Range == end..<end)
    }
}
