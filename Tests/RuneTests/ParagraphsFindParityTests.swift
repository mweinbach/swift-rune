import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Find matches in editable paragraphs")
struct ParagraphsFindParityTests {
    #if canImport(CoreText) && canImport(CoreGraphics)
    @Test("a find range across packed runs shapes only its intersecting lines")
    func packedRuns() throws {
        let system = TextSystem()
        var style = TextStyle(size: 14, weight: 400)
        style.wrap = .wrap
        let text = Array(repeating: "abcd", count: 1350).joined(separator: "\n")
        var request = ParagraphRequest(field: 1, forced: .ltr, startFlow: .ltr)
        func layout() -> TextLayoutBox {
            system.layoutInput(text: text, spans: nil, pills: [], style: style, maxWidth: 300,
                               pixelScale: 2, emitGlyphs: false, request: request)
        }
        let waiting = try #require(layout().paragraphs)
        let packed = waiting.paragraphs.first(where: { $0.run })
        let firstRun = try #require(packed)
        let mark = TextHighlight((firstRun.end - 1)..<(firstRun.end + 3), bg: .white)
        request.highlights = [mark]
        let box = layout()
        let filled = try #require(box.paragraphs)
        #expect(waiting.waitingLines - filled.waitingLines == 2)
        #expect(filled.piece(at: mark.byteRange.lowerBound).layout.authText == "abcd")
        #expect(filled.piece(at: mark.byteRange.upperBound - 1).layout.authText == "abcd")
        let quads = TextHighlightPainter.fieldQuads(marks: [mark], box: box, system: system, origin: .zero,
                                                    transform: Vec2(1, 1), pixelScale: 2)
        #expect(quads.count == 2)
        let first = try #require(quads.first)
        let last = try #require(quads.last)
        #expect(first.rect.y < last.rect.y)
    }
    #endif

    struct State {
        var field = TextEdit("abc\néx", multiline: true)
        var secureField = TextEdit("abc\néx", multiline: true)
    }

    @Test("a secure match in an earlier viewport leaves reveal ownership with the field that has boxes")
    func firstVisibleMatchOwnsReveal() throws {
        let mark = TextHighlight(0..<1, bg: .white, key: "match")
        let rt = matchRuntime(mark, privateBinding: \State.secureField)
        _ = rt.frame(at: 0)
        #expect(rt.state.secureField.isSecure && !rt.state.field.isSecure)
        let hit = try #require(rt.highlightTargetWithNode(selector: "match"))
        let onlyPublic = try #require(rt.highlightTargetWithNode(selector: "public/match"))
        #expect(hit.nodeIndex == onlyPublic.nodeIndex)
        #expect(hit.rect == onlyPublic.rect)
    }

    private func matchRuntime(_ mark: TextHighlight, privateBinding: WritableKeyPath<State, TextEdit>) -> Runtime<State> {
        Runtime<State>(state: State(), viewport: Vec2(240, 160), pixelScale: 2) { _, _ in
            col().children([
                col().key("private-pane").size(240, 80).scrollY().child(
                    textInput(key: "private", privateBinding).secure().textHighlight(mark)
                ),
                col().key("public-pane").size(240, 80).scrollY().child(
                    textInput(key: "public", \State.field).textHighlight(mark)
                )
            ])
        }
    }

    @Test func secureOverrideProtectsEveryViewOfTheSameModel() {
        let rt = matchRuntime(TextHighlight(0..<1, bg: .white, key: "match"), privateBinding: \State.field)
        _ = rt.frame(at: 0)
        #expect(rt.state.field.isSecure)
        #expect(rt.highlightTargetWithNode(selector: "match") == nil)
        #expect(rt.highlightTargetWithNode(selector: "public/match") == nil)
    }

    @Test("both paint paths and layout reads place the match at the authored bytes in the second paragraph")
    func fieldMatchPaintAndRead() throws {
        try verifyFieldMatch(verticalPadding: 0)
        try verifyFieldMatch(verticalPadding: 1)
    }

    private func verifyFieldMatch(verticalPadding: Float) throws {
        let ink = Color.srgb(1, 0, 0, 1)
        let background = Color.srgb(0, 1, 0, 1)
        let rt = Runtime<State>(state: State(), viewport: Vec2(240, 120), pixelScale: 2) { _, _ in
            textInput(key: "field", \State.field).size(240, 120)
                .textHighlight(TextHighlight(6..<7, bg: background, fg: ink).vpad(verticalPadding).key("match"))
        }
        let ref = rt.frame(at: 0)
        let hit = try #require(rt.highlightTargetWithNode(selector: "field/match"))
        #expect(hit.rect.y > 0)
        let red = ink.simd4(srgb: rt.srgbBlend)
        let green = background.simd4(srgb: rt.srgbBlend)
        let mark = try #require(ref.primitives.first { $0.fill == green })
        #expect(abs(mark.rect.x / 2 - hit.rect.x) < 0.01)
        // The target is the text range. Only its painted background includes padding.
        if verticalPadding == 0 {
            #expect(abs(mark.rect.y / 2 - hit.rect.y) < 0.01)
        } else {
            #expect(abs(mark.rect.y / 2 + verticalPadding - hit.rect.y) < 0.01)
        }
        #expect(ref.primitives.filter { $0.kind == .glyph && $0.fill == red }.count == 1)
        let metal = rt.renderFrame(at: 0.01)
        #expect(metal.instances.contains { $0.fill == green })
        #expect(metal.instances.filter { $0.fill == red }.count == 1)

        rt.update { state, _ in state.field.isSecure = true }
        let secure = rt.frame(at: 0.02)
        #expect(rt.highlightTargetWithNode(selector: "field/match") == nil)
        #expect(!secure.primitives.contains { $0.fill == red || $0.fill == green })
    }
}
