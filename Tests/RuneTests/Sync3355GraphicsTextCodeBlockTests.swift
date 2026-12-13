import Testing
@testable import Rune

/// Upstream `19d4ccfee` (#3209): rich code-block line-number gutter, padding and spacing
/// (`rune-edit/src/rich_tests.rs`, `runtime/tests/rich_code_block.rs`).
@MainActor
@Suite("Sync3355 rich code block gutter, padding and spacing")
struct Sync3355GraphicsTextCodeBlockTests {
    private struct State {
        var field: TextEdit
    }

    private let width: Float = 220
    private let scale: Float = 2
    private let padding: Float = 6
    private let font = TextStyle(size: 14, lineHeight: 20, family: .monospace, wrapAnywhere: true)
    private let green = Color.srgb(0, 1, 0, 1).simd4(srgb: true)
    private let magenta = Color.srgb(1, 0, 1, 1).simd4(srgb: true)
    private let cyan = Color.srgb(0, 1, 1, 1).simd4(srgb: true)

    private func runtime(_ field: TextEdit, _ style: CodeBlockStyle) -> Runtime<State> {
        let height: Float = 420
        let palette = RichStyle(codeBlockBg: .srgb(0, 1, 0, 1))
        return Runtime(state: State(field: field), viewport: Vec2(width, height), pixelScale: scale) { [font, width, padding] _, _ in
            textInput(key: "field", \State.field).size(width, height).p(padding).font(font).richStyle(palette)
                .codeBlockStyle(style)
        }
    }

    @Test("CodeBlockStyle builders clamp, keep colours, and leave RichStyle literal-safe")
    func builders() {
        // RichStyle stays constructible with every field spelled out.
        let literal = RichStyle(codeFg: nil, codeBg: .black, codeBlockBg: .black, link: .white, quoteBar: .white, marker: nil)
        #expect(literal.codeBlockBg == .black)

        let def = CodeBlockStyle()
        #expect(def == .default)
        #expect(!def.hasLineNumbers)
        #expect(def.padX == nil)
        #expect(def.padY == nil)
        #expect(def.spacingY == 0)
        #expect(def.lineNumberColorValue == nil)
        #expect(def.gutterDividerValue == nil)
        #expect(def.layout.isDefault)

        let custom = CodeBlockStyle()
            .lineNumbers(true)
            .padding(-4, .nan)
            .spacing(-2)
            .lineNumberColor(.white)
            .gutterDivider(.black)
        #expect(custom.hasLineNumbers)
        #expect(custom.padX == 0)
        #expect(custom.padY == 0)
        #expect(custom.spacingY == 0)
        #expect(custom.lineNumberColorValue == .white)
        #expect(custom.gutterDividerValue == .black)
        #expect(!custom.layout.isDefault)

        let spaced = CodeBlockStyle().padding(4, 6).spacing(10)
        #expect(spaced.layout.hasVerticalSpacing)
        #expect(spaced.layout.verticalGapPx(scale: 2) == 32)
        #expect(spaced.layout.paintPadYPx(scale: 2, tk: 1) == 12)
        #expect(CodeBlockLayout.default.paintPadYPx(scale: 2, tk: 1) == 4)
        #expect(CodeBlockLayout.default.paintPadYPx(scale: 2, tk: 0.5) == 2)
        #expect(!CodeBlockStyle().padding(4, 0).layout.hasVerticalSpacing)

        let el: El<Int> = text("x").codeLineNumbers(true).codePadding(3, 5).codeSpacing(7)
            .codeLineNumberColor(.white).codeGutterDivider(.transparent)
        let s = el.textStyle.codeBlockStyle
        #expect(s.hasLineNumbers && s.padX == 3 && s.padY == 5 && s.spacingY == 7)
        #expect(s.lineNumberColorValue == .white && s.gutterDividerValue == .transparent)
        let plainEl: El<Int> = text("x")
        #expect(plainEl.codeBlockStyle(custom).textStyle.codeBlockStyle == custom)
        #expect(plainEl.textStyle.codeBlockStyle == .default)
    }

    @Test("digit columns, line geometry and padding follow block.rs")
    func geometry() {
        #expect(codeDigitsForCount(0) == 2)
        #expect(codeDigitsForCount(1) == 2)
        #expect(codeDigitsForCount(99) == 2)
        #expect(codeDigitsForCount(100) == 3)
        #expect(codeDigitsForCount(12_345) == 5)
        let blocks: [Block] = [.paragraph] + Array(repeating: .code, count: 120) + [.quote, .code]
        #expect(codeRunDigits(blocks, 0) == 2)
        #expect(codeRunDigits(blocks, 1) == 3)
        #expect(codeRunDigits(blocks, 120) == 3)
        #expect(codeRunDigits(blocks, 122) == 2)
        #expect(codeRunDigits(blocks, 500) == 2)

        let size: Float = 14
        let legacy = CodeBlockLayout.default.lineGeometry(fontSize: size, scale: 2, digits: 0)
        let indent = (Block.code.indentPt(fontSize: size) * 2).rounded()
        #expect(legacy == CodeLineGeometry(textX: indent, rightPad: indent, numberRightX: 0, dividerX: nil))
        #expect(Block.code.padPxWith(fontSize: size, scale: 2, code: .default, digits: 0) == SIMD2(indent, indent))
        #expect(Block.quote.padPxWith(fontSize: size, scale: 2, code: .default, digits: 0)
            == SIMD2((Block.quote.indentPt(fontSize: size) * 2).rounded(), 0))

        let numbered = CodeBlockLayout(padX: 4, lineNumbers: true)
        let g = numbered.lineGeometry(fontSize: size, scale: 2, digits: 2)
        let numW = (2 * size * 0.65).rounded(.up)
        #expect(g.numberRightX == ((4 + numW) * 2).rounded())
        #expect(g.dividerX == ((4 + numW + 7) * 2).rounded())
        #expect(g.textX == ((4 + numW + 7 + 1 + 9) * 2).rounded())
        #expect(g.rightPad == 8)
        let wide = numbered.lineGeometry(fontSize: size, scale: 2, digits: 3)
        #expect(wide.textX > g.textX)
        #expect(numbered.lineGeometry(fontSize: size, scale: 2, digits: 1) == g)
    }

    @Test("line numbers move every code line past the gutter and wrap inside it on each backend")
    func gutterShiftsAndWraps() {
        let system = TextSystem()
        let text = String(repeating: "0", count: 40) + "\nab"
        var code = TextStyle(size: 16, family: .monospace, wrap: .wrap, wrapAnywhere: true)
        code.paragraphBlocks = [.code, .code]
        code.codeBlockStyle = CodeBlockStyle().lineNumbers(true)
        let geom = code.codeBlockStyle.layout.lineGeometry(fontSize: 16, scale: scale, digits: 2)
        var base = code
        base.paragraphBlocks = []
        base.codeBlockStyle = .default
        let inner = 200 - (geom.textX + geom.rightPad) / scale
        func check(_ shape: (TextStyle, Float) -> ShapedText) {
            let lines = system.visualLines(in: shape(code, 200))
            let plain = system.visualLines(in: shape(base, inner))
            #expect(lines.count == plain.count)
            #expect(lines.map(\.utf8End) == plain.map(\.utf8End))
            #expect(lines.allSatisfy { abs($0.originX - geom.textX / scale) < 0.001 })
        }
        check { style, width in system.shape(text: text, style: style, maxWidth: width, pixelScale: scale) }
        check { style, width in system.shapePortable(text: text, style: style, maxWidth: width, pixelScale: scale) }
    }

    @Test("portable wraps, blank lines and measurement share one gap per code run")
    func portableWrappedCodeSpacing() throws {
        let system = TextSystem()
        let text = String(repeating: "M", count: 20) + "\n\nz"
        var code = TextStyle(size: 14, lineHeight: 20, family: .monospace, wrap: .wrap, wrapAnywhere: true)
        code.paragraphBlocks = [.code, .code, .paragraph]
        code.codeBlockStyle = CodeBlockStyle().padding(0, 3).spacing(5)
        for emitGlyphs in [false, true] {
            let result = system.shapePortable(text: text, style: code, maxWidth: 60,
                                              pixelScale: scale, emitGlyphs: emitGlyphs)
            let lines = system.visualLines(in: result)
            try #require(lines.count > 3)
            let expected: [Float] = lines.indices.map { i in
                Float(i) * 20 + (i == lines.count - 1 ? 16 : 8)
            }
            #expect(lines.map(\.originY) == expected)
            #expect(lines.indices.map { result.lineTopPt($0) } == expected)
            #expect(result.size.y == Float(lines.count) * 20 + 16)
            #expect(result.lineBaselinesPx.count == expected.count)
            if let base = result.lineBaselinesPx.first {
                #expect(result.lineBaselinesPx.map { $0 - base } == expected.map { ($0 - 8) * scale })
            }
        }
    }

    @Test("padding and spacing push code runs down and grow the layout without moving other lines")
    func verticalSpacing() throws {
        let system = TextSystem()
        var style = TextStyle(size: 14, lineHeight: 20, family: .monospace, wrap: .wrap)
        style.paragraphBlocks = [.paragraph, .code, .code, .paragraph, .code]
        let plainShaped = system.shape(text: "p\nc\nc\np\nc", style: style, maxWidth: 200, pixelScale: scale)
        style.codeBlockStyle = CodeBlockStyle().padding(4, 6).spacing(10)
        let shaped = system.shape(text: "p\nc\nc\np\nc", style: style, maxWidth: 200, pixelScale: scale)
        let gap: Float = 16
        let tops = (0..<5).map { shaped.lineTopPt($0) }
        #expect(tops == [0, 20 + gap, 40 + gap, 60 + 2 * gap, 80 + 3 * gap])
        let lines = system.visualLines(in: shaped)
        #expect(lines.map(\.originY) == tops)
        #expect(abs(shaped.size.y - (plainShaped.size.y + 4 * gap)) < 0.01)
        #expect((0..<5).allSatisfy { shaped.lineBoxHeightPt($0) == 20 })
        // Hit-testing inside a code line resolves to that line.
        #expect(shaped.lineIndex(atLocalY: tops[2] + 5, lineCount: 5) == 2)

        // An empty code block keeps its spacing above and below.
        var empty = TextStyle(size: 14, lineHeight: 20, family: .monospace, wrap: .wrap)
        empty.paragraphBlocks = [.code]
        empty.codeBlockStyle = style.codeBlockStyle
        let blank = system.shape(text: "", style: empty, maxWidth: 200, pixelScale: scale)
        #expect(blank.lineTopPt(0) == gap)
        #expect(blank.size.y >= 20 + 2 * gap)

        // The default style keeps the legacy geometry exactly.
        style.codeBlockStyle = .default
        let legacy = system.shape(text: "p\nc\nc\np\nc", style: style, maxWidth: 200, pixelScale: scale)
        #expect(legacy.grownLineTopsPt.isEmpty)
        #expect(legacy.size == plainShaped.size)
    }

    @Test("gutter numbers, divider and background paint once per logical line in their colours")
    func gutterPaint() throws {
        let paragraphs = [String(repeating: "x", count: 40), "b", "c"]
        let style = CodeBlockStyle().lineNumbers(true).padding(4, 6)
            .lineNumberColor(.srgb(1, 0, 1, 1)).gutterDivider(.srgb(0, 1, 1, 1))
        let rt = runtime(.fromRichParts(text: paragraphs.joined(separator: "\n"), blocks: [.code, .code, .code]), style)
        let ref = rt.frame(at: 0)
        let shaped = try #require(rt.nodeTextLayouts.values.first(where: { $0.isInput })?.box.shaped)
        let lines = rt.textSystem.visualLines(in: shaped)
        #expect(lines.count > 3)
        let geom = style.layout.lineGeometry(fontSize: font.size, scale: scale, digits: 2)
        #expect(lines.allSatisfy { abs($0.originX - geom.textX / scale) < 0.001 })

        // One number per paragraph, not per wrapped line, each on its paragraph's first line.
        let numbers = ref.primitives.filter { $0.kind == .glyph && $0.fill == magenta }.sorted { $0.rect.y < $1.rect.y }
        #expect(numbers.count == 3)
        let origin = padding * scale
        let firstLines = try [0, paragraphs[0].utf8.count + 1, paragraphs[0].utf8.count + 3].map { start in
            try #require(lines.firstIndex(where: { $0.utf8Start == start }))
        }
        #expect(firstLines[1] > 1)
        for (n, line) in zip(numbers, firstLines) {
            let top = origin + shaped.lineTopPt(line) * scale
            #expect(n.rect.y >= top && n.rect.y + n.rect.w <= top + shaped.lineBoxHeightPt(line) * scale + 1)
        }
        // Numbers end at the gutter's right edge.
        for n in numbers {
            #expect(n.rect.x + n.rect.z <= origin + geom.numberRightX + 1)
        }

        let topPx = origin + shaped.lineTopPt(0) * scale
        let bottomPx = origin + (shaped.lineTopPt(lines.count - 1) + shaped.lineBoxHeightPt(lines.count - 1)) * scale
        let pad: Float = 12
        let bg = ref.primitives.filter { $0.kind == .roundedRect && $0.fill == green }
        #expect(bg.map(\.rect) == [SIMD4(origin, topPx - pad, (width - 2 * padding) * scale, bottomPx - topPx + 2 * pad)])
        let divider = ref.primitives.filter { $0.fill == cyan }
        #expect(divider.map(\.rect) == [SIMD4(origin + (geom.dividerX ?? 0), topPx - pad, 2, bottomPx - topPx + 2 * pad)])

        let metal = rt.renderFrame(at: 0.01)
        let gpuNumbers = metal.instances.filter { $0.params.y == KIND_GLYPH && $0.fill == magenta }
        #expect(gpuNumbers.map(\.rect) == numbers.map(\.rect))
        #expect(metal.instances.filter { $0.fill == cyan }.map(\.rect) == divider.map(\.rect))
    }

    @Test("caret, hit-testing and the transparent divider follow the gutter; more lines widen it")
    func caretAndDigitScaling() throws {
        let paragraphs = (1...12).map { "l\($0)" }
        let style = CodeBlockStyle().lineNumbers(true).gutterDivider(.transparent)
        let rt = runtime(.fromRichParts(text: paragraphs.joined(separator: "\n"), blocks: Array(repeating: .code, count: 12)), style)
        let ref = rt.frame(at: 0)
        let shaped = try #require(rt.nodeTextLayouts.values.first(where: { $0.isInput })?.box.shaped)
        let geom = style.layout.lineGeometry(fontSize: font.size, scale: scale, digits: 2)
        let caret = rt.textSystem.caretRect(in: shaped, utf8Offset: 0, upstream: false, pixelScale: scale)
        #expect(abs(caret.x - geom.textX / scale) < 0.001)
        let hit = rt.textSystem.hitTestUTF8Offset(in: shaped, localX: 0, localY: shaped.lineTopPt(1) + 2, pixelScale: scale)
        #expect(hit == 3)
        #expect(ref.primitives.filter { $0.fill == cyan }.isEmpty)
        let gutterInk = ref.primitives.filter { $0.kind == .glyph && $0.rect.x + $0.rect.z <= (padding * scale) + geom.numberRightX + 1 }
        #expect(!gutterInk.isEmpty)

        var many = TextStyle(size: 14, family: .monospace, wrap: .wrap)
        many.paragraphBlocks = Array(repeating: .code, count: 100)
        many.codeBlockStyle = style
        let wide = rt.textSystem.shape(text: Array(repeating: "x", count: 100).joined(separator: "\n"), style: many, maxWidth: 300, pixelScale: scale)
        let wideGeom = style.layout.lineGeometry(fontSize: 14, scale: scale, digits: 3)
        #expect(rt.textSystem.visualLines(in: wide).allSatisfy { abs($0.originX - wideGeom.textX / scale) < 0.001 })
    }
}
