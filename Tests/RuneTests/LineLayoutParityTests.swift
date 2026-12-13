import Testing
@testable import Rune

@Suite("Source-line geometry")
@MainActor
struct LineLayoutParityTests {
    private let mono = TextStyle(size: 14, lineHeight: 20, family: .monospace, wrap: .wrap, wrapAnywhere: true)
    private let request = ParagraphRequest(field: 73, forced: .ltr, startFlow: .ltr)

    @Test("Canonical layouts share the plain cache key and do not allocate element storage")
    func defaults() {
        let empty = LineLayout(firstLineX: -.zero, wrapX: .infinity)
        #expect(empty.isDefault && !empty.hasNegativeOffset)
        #expect(empty.normalized().firstLineX.bitPattern == 0)
        #expect(mono.lineLayouts([empty, LineLayout(firstLineX: .nan)]) == mono)
        let label = text("abc") as El<Int>
        #expect(label.lineLayouts([empty])._cold == nil)
        let first = LineLayout(firstLineX: -24, wrapX: 18)
        let decorated = label.lineLayouts([first, empty]).font(mono)
        #expect(decorated.lineLayoutValues == [first])
        #expect(decorated.lineLayouts([]).textStyle == mono)
        #expect(decorated.secure().lineLayoutValues.isEmpty)
        #expect(label.secure().lineLayouts([first]).lineLayoutValues.isEmpty)
        let system = TextSystem()
        let a = system.layoutKeyed(text: "abc", style: mono, maxWidth: 90, pixelScale: 1, emitGlyphs: false)
        let b = system.layoutKeyed(text: "abc", style: mono.lineLayouts([empty]), maxWidth: 90, pixelScale: 1, emitGlyphs: false)
        #expect(a === b)
        let rtl = LineLayout(wrapX: 30, nowrap: true)
        let mixed: El<Int> = text("Hello\nשלום").lineLayouts([first, rtl]).dirByParagraph()
        #expect(mixed.children.map(\.lineLayoutValues) == [[first], [rtl]])
    }

    @Test("Negative starts widen first lines and continuation offsets do not move the right edge")
    func wrapAndHitTesting() throws {
        let first = String(repeating: "m", count: 70)
        let second = String(repeating: "p", count: 68)
        let text = first + "\n" + second + "\nplain"
        let style = mono.lineLayouts([LineLayout(firstLineX: -24), LineLayout(wrapX: 18)])
        let system = TextSystem()
        let scale: Float = 1.5
        let width: Float = 132
        let plain = system.shape(text: text, style: mono, maxWidth: width, pixelScale: scale)
        let end = try #require(system.visualLines(in: plain).first).utf8End
        let paragraphs = system.layoutParagraphs(text: text, style: style, maxWidth: width,
                                                 pixelScale: scale, request: request)
        let portable = system.shapePortable(text: text, style: style, maxWidth: width, pixelScale: scale)
        let single = system.shape(text: text, style: style, maxWidth: width, pixelScale: scale)
        for shaped in [single, paragraphs.composed, portable] {
            let all = system.visualLines(in: shaped)
            #expect(all.count > 5)
            #expect(try #require(all.first).originX == -24)
            if shaped.lineCount == single.lineCount {
                #expect(try #require(all.first).utf8End > end)
            }
            for (i, line) in all.enumerated() {
                let byte = line.utf8Start
                let x: Float = i == 0 ? -24 : (byte > 71 && byte < 140 ? 18 : 0)
                #expect(abs(line.originX - x) < 0.1)
                #expect(x + shaped.lineAdvancePx(at: i) / scale <= width + 1)
                let caret = system.caretRect(in: shaped, utf8Offset: byte, upstream: false, pixelScale: scale)
                #expect(abs(caret.x - x) < 0.1)
                let hit = system.hitTestUTF8Offset(in: shaped, localX: x + 0.1, localY: line.originY + 4, pixelScale: scale)
                #expect(hit == byte)
                let selection = system.selectionRects(in: shaped, utf8Range: byte..<(byte + 1), pixelScale: scale)
                #expect(selection.contains { abs($0.x - x) < 0.1 && abs($0.y - line.originY) < 1 })
            }
        }
    }

    @Test("Per-source-line nowrap survives alignment, paragraph layout and overflow")
    func mixedNowrap() throws {
        let prose = String(repeating: "word ", count: 12)
        let wide = String(repeating: "abcdef", count: 16)
        let text = prose + "\n" + wide + "\n" + prose
        let rule = LineLayout(firstLineX: 16, nowrap: true)
        let system = TextSystem()
        for align: TextAlign in [.leading, .center, .trailing, .justified] {
            var style = mono.lineLayouts([LineLayout(), rule, LineLayout(wrapX: 20)])
            style.align = align
            let paras = system.layoutParagraphs(text: text, style: style, maxWidth: 145, pixelScale: 2, request: request)
            #expect(paras.paragraphs.count == 3 && paras.fullWidth > 500)
            let single = system.shape(text: text, style: style, maxWidth: 145, pixelScale: 2)
            for shaped in [single, paras.composed] {
                let lines = system.visualLines(in: shaped)
                let unwrapped = lines.filter { (61..<157).contains($0.utf8Start) }
                #expect(unwrapped.count == 1)
                let line = try #require(unwrapped.first)
                #expect(line.originX == 16 && line.utf8End == 157)
                #expect(lines.filter { $0.utf8Start > 157 }.count > 1)
                #expect(lines.filter { $0.utf8Start < 61 }.count > 1)
            }
        }
    }

    @Test("Changing a line layout reuses shaped runs and only rebreaks the affected paragraph")
    func cacheIsolation() {
        let system = TextSystem()
        let text = "A long first paragraph with wrapped text\nAnother long paragraph with wraps\nLast"
        let modified = mono.lineLayouts([LineLayout(), LineLayout(firstLineX: -20, wrapX: 28)])
        func box(_ style: TextStyle) -> TextLayoutBox {
            system.layoutKeyed(text: text, style: style, maxWidth: 110, pixelScale: 1, emitGlyphs: false)
        }
        let base = box(mono)
        let before = system.shapedCount
        let changed = box(modified)
        #expect(base !== changed && box(modified) === changed)
        #if canImport(CoreText) || canImport(CRuneDesktopText)
        #expect(system.shapedCount == before)
        #endif
        func paragraphs(_ style: TextStyle) -> ParagraphLayout {
            system.layoutParagraphs(text: text, style: style, maxWidth: 110, pixelScale: 1, request: request)
        }
        let old = paragraphs(mono)
        let new = paragraphs(modified)
        #expect(old !== new && new === paragraphs(modified))
        #expect(old.paragraphs[0].layout === new.paragraphs[0].layout)
        #expect(old.paragraphs[1].layout !== new.paragraphs[1].layout)
        #expect(old.paragraphs[2].layout === new.paragraphs[2].layout)
        #expect(new.paragraphs[1].layout.shaped.lineOriginXPt(at: 1) == 28)
        #expect(old.paragraphs[1].layout.shaped.lineOriginXPt(at: 1) == 0)
    }

    @Test("Blank lines, mixed first-line and hanging indents, and oversized values")
    func emptyAndHuge() {
        let system = TextSystem()
        let style = mono.lineLayouts([LineLayout(firstLineX: 24), LineLayout(firstLineX: -18)])
        for text in ["", "top\n\nbottom"] {
            let p = system.layoutParagraphs(text: text, style: style, maxWidth: 180, pixelScale: 2, request: request)
            let offset = text.isEmpty ? 0 : 4
            let caret = system.caretRect(in: p.composed, utf8Offset: offset, pixelScale: 2)
            #expect(caret.x == (text.isEmpty ? 24 : -18))
        }
        let sample = String(repeating: "a", count: 40)
        let both = style.textIndent(5).hangingIndent(10)
        let shifted = system.shape(text: sample, style: both, maxWidth: 115, pixelScale: 2)
        #expect(shifted.lineOriginXPt(at: 0) == 29)
        #expect(shifted.lineOriginXPt(at: 1) == 10)
        let huge = mono.lineLayouts([LineLayout(firstLineX: .greatestFiniteMagnitude, wrapX: 9999)])
        let wide = system.shape(text: "word1 word2 word3", style: huge.hangingIndentChars(4),
                                maxWidth: 180, pixelScale: 2, emitGlyphs: false)
        #expect(wide.size.x.isFinite && wide.size.y.isFinite && wide.lineCount > 1)
    }

    @Test("Right-to-left paragraphs offset their inline start at the right edge")
    func rightToLeft() {
        let system = TextSystem()
        var style = mono.lineLayouts([LineLayout(firstLineX: -36, wrapX: 40)])
        style.direction = .rtl
        let text = String(repeating: "א", count: 100)
        let shaped = system.shape(text: text, style: style, maxWidth: 220, pixelScale: 1)
        let all = system.visualLines(in: shaped)
        #expect(all.count >= 3)
        for (i, line) in all.enumerated() {
            let edge = line.originX + shaped.lineAdvancePx(at: i)
            #expect(abs(edge - (i == 0 ? 256 : 180)) < 1)
        }
    }

    @Test("Preedit insertions and multiline replacements preserve committed layout suffixes")
    func remaps() {
        struct Model { var edit: TextEdit }
        let a = LineLayout(firstLineX: -16)
        let b = LineLayout(firstLineX: 24, wrapX: 32)
        let c = LineLayout(nowrap: true)
        let field = textInput(key: "field", \Model.edit).lineLayouts([a, b, c])
        var edit = TextEdit("first\nsecond\nthird")
        func display(_ editor: TextEdit) -> [LineLayout] {
            ElDisplayResolver.resolveInput(el: field, edit: editor).style.lineLayouts
        }
        edit.setCursor(utf8Offset: 2, extendSelection: false)
        edit.setPreedit("X\nY\nZ")
        #expect(display(edit) == [a, a, a, b, c])
        edit.setPreedit("")
        edit.setSelection(anchor: 2, focus: 9)
        edit.setPreedit("mid")
        #expect(display(edit) == [a, c])
        edit.setPreedit("p\nq\nr")
        #expect(display(edit) == [a, a, a, c])
        edit.setPreedit("")
        #expect(display(edit) == [a, b, c])
        edit.setConcealed([2..<9])
        #expect(display(edit) == [a, c])
        edit.isSecure = true
        #expect(display(edit).isEmpty)
    }
}
