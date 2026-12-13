import Testing
@testable import Rune
@testable import RuneRef

@Suite("Styled line lowering")
struct ReferenceDecorationParityTests {
    private let magenta = Color(r: 1, g: 0, b: 1)
    private let styled = Float(PrimitiveKind.dashedRing.rawValue)

    @Test("Both frame builders publish the same dotted, dashed and wavy marks")
    func label() throws {
        let decos: [TextDecoration] = [
            .underline(0..<5).dotted().color(magenta),
            .overline(0..<5).dashed().color(magenta),
            .strikethrough(0..<5).wavy().color(magenta)
        ]
        let rt = Runtime<Void>(state: (), viewport: Vec2(260, 100), pixelScale: 2) { _, _ in
            text("abcde").key("word").size(160, 40).textDecorations(decos)
        }
        let a = rt.frame(at: 0).primitives.filter { $0.params.y == styled }
        let b = rt.renderFrame(at: 0).instances.filter { $0.params.y == KIND_DASHED }
        #expect(a.count == 3)
        #expect(b.count == 3)
        #expect(Set(a.map(\.uv.w)) == [1, 2, 3])
        for ref in a {
            let native = try #require(b.first { $0.uv.w == ref.uv.w })
            #expect(ref.rect == native.rect)
            #expect(ref.uv == native.uv)
            #expect(ref.fill == magenta.simd4(srgb: rt.srgbBlend))
            #expect(ref.params.x == native.params.x)
        }
    }

    @Test("Editable decorations use the field’s model range and stay private in secure fields")
    func field() {
        struct State { var edit = TextEdit("hello") }
        for secure in [false, true] {
            let rt = Runtime<State>(state: State(), viewport: Vec2(260, 100)) { _, _ in
                textInput(key: "field", \.edit).size(200, 60).secure(secure)
                    .textDecoration(.underline(0..<5).wavy().thickness(1))
            }
            let a = rt.frame(at: 0).primitives.filter { $0.params.y == styled }
            let b = rt.renderFrame(at: 0).instances.filter { $0.params.y == KIND_DASHED }
            #expect(a.count == (secure ? 0 : 1))
            #expect(b.count == a.count)
            #expect(a.first?.uv == b.first?.uv)
        }
    }

    @Test("Only nonempty UTF-8 ranges survive and invalid thickness leaves the default")
    func sanitize() {
        let el: El<Void> = text("abc").textDecorations([
            .underline(-10 ..< -1), .underline(0..<0), .overline(1..<3).offset(-2).thickness(.nan)
        ])
        #expect(el.textDecorations.count == 1)
        #expect(el.textDecorations.first?.thickness == nil)
        #expect(el.textDecorations.first?.offset == -2)
    }
}
