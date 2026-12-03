import Testing
@testable import Rune

/// Upstream `c49e2103e` (#3322 / #3351): `hanging_indent` / `hanging_indent_chars`
/// (`rune-text/src/layout/hanging_indent_tests.rs`, `runtime/tests/hanging_indent.rs`).
@MainActor
@Suite("Sync3355 hanging indent")
struct Sync3355GraphicsTextHangingIndentTests {
    private let scale: Float = 2

    private func mono(_ size: Float = 14) -> TextStyle {
        TextStyle(size: size, lineHeight: 20, family: .monospace, wrap: .wrap, wrapAnywhere: true)
    }

    /// Visual lines of `text` with each line's paragraph index.
    private func lines(_ system: TextSystem, _ shaped: ShapedText, _ text: String) -> [(start: Int, end: Int, x: Float, para: Int)] {
        let breaks = text.utf8.enumerated().filter { $0.element == 0x0A }.map(\.offset)
        return system.visualLines(in: shaped).map { l in
            (l.utf8Start, l.utf8End, l.originX, breaks.filter { $0 < l.utf8Start }.count)
        }
    }

    /// Shaped advance (points, trailing spaces included) of `prefix` alone in `style`.
    private func prefixWidth(_ system: TextSystem, _ prefix: String, _ style: TextStyle) -> Float {
        var plain = style
        plain.wrap = .noWrap
        plain.hangingIndent = .none
        return system.shape(text: prefix, style: plain, maxWidth: nil, pixelScale: scale).lastLineWidthPx / scale
    }

    @Test("builders validate input, clear on zero and store on the text style")
    func builders() {
        #expect(HangingIndent.fromPoints(.nan) == nil)
        #expect(HangingIndent.fromPoints(.infinity) == nil)
        #expect(HangingIndent.fromPoints(0) == HangingIndent.none)
        #expect(HangingIndent.fromPoints(-3) == HangingIndent.none)
        #expect(HangingIndent.fromPoints(64) == .points(64))
        #expect(HangingIndent.fromChars(0) == HangingIndent.none)
        #expect(HangingIndent.fromChars(9) == .chars(9))
        #expect(HangingIndent.fromChars(Int.max) == .chars(UInt32.max))
        #expect(HangingIndent.none.isNone && !HangingIndent.chars(1).isNone)
        #expect(HangingIndent.none.hashBits == (0, 0))
        #expect(HangingIndent.points(2).hashBits == (1, Float(2).bitPattern))
        #expect(HangingIndent.chars(9).hashBits == (2, 9))
        #expect(HangingIndent.points(-1).hashBits == (0, 0))

        let plain: El<Int> = text("web | GET")
        #expect(plain.textStyle.hangingIndent.isNone)
        let points = plain.hangingIndent(64)
        #expect(points.textStyle.hangingIndent == .points(64))
        #expect(points.hangingIndent(.nan).textStyle.hangingIndent == .points(64))
        #expect(points.hangingIndent(0).textStyle.hangingIndent == HangingIndent.none)
        #expect(points.hangingIndentChars(9).textStyle.hangingIndent == .chars(9))
        #expect(points.hangingIndentChars(9).hangingIndentChars(0).textStyle.hangingIndent == HangingIndent.none)
        var inPlace = plain
        inPlace.setHangingIndentChars(4)
        #expect(inPlace.textStyle.hangingIndent == .chars(4))
        inPlace.setHangingIndent(-1)
        #expect(inPlace.textStyle.hangingIndent == HangingIndent.none)
        #expect(TextStyle().hangingIndent(12).hangingIndent == .points(12))
        #expect(TextStyle().hangingIndentChars(3).hangingIndent == .chars(3))
        // Order-independent with `font(_:)`, as upstream's cold field is.
        #expect(plain.hangingIndent(8).font(mono()).textStyle.hangingIndent == .points(8))
        #expect(plain.hangingIndent(8).font(mono().hangingIndentChars(2)).textStyle.hangingIndent == .chars(2))
        // Layout keys see the indent; shaping keys do not.
        #expect(mono().hangingIndent(10) != mono().hangingIndent(20))
    }

    @Test("points indent every paragraph's continuation lines and keep first lines flush, on each backend")
    func pointsEveryParagraph() {
        let system = TextSystem()
        let text = String(repeating: "a", count: 60) + "\n" + String(repeating: "b", count: 45) + "\nc"
        let style = mono().hangingIndent(24)
        let hang = (24 * scale).rounded() / scale
        func check(_ shape: (TextStyle, Float) -> ShapedText) {
            let shaped = shape(style, 200)
            let indented = lines(system, shaped, text)
            #expect(indented.count >= lines(system, shape(mono(), 200), text).count)
            for (i, l) in indented.enumerated() {
                let first = i == 0 || indented[i - 1].para != l.para
                #expect(abs(l.x - (first ? 0 : hang)) < 0.01)
            }
            #expect(Set(indented.map(\.para)) == [0, 1, 2])
            // Continuation lines wrap inside the indent.
            for (i, l) in indented.enumerated() where i > 0 && indented[i - 1].para == l.para {
                #expect(l.x + shaped.lineAdvancePx(at: i) / scale <= 200 + 0.5)
            }
        }
        check { s, w in system.shape(text: text, style: s, maxWidth: w, pixelScale: scale) }
        check { s, w in system.shapePortable(text: text, style: s, maxWidth: w, pixelScale: scale) }
    }

    @Test("chars align continuation lines under each paragraph's own prefix, spans and fonts included")
    func charsUnderPrefix() {
        let system = TextSystem()
        let text = "web    | " + String(repeating: "x", count: 50) + "\napi    | " + String(repeating: "y", count: 50)
        let style = mono().hangingIndentChars(9)
        let shaped = system.shape(text: text, style: style, maxWidth: 220, pixelScale: scale)
        let prefixes = [prefixWidth(system, "web    | ", mono()), prefixWidth(system, "api    | ", mono())]
        let all = lines(system, shaped, text)
        #expect(all.count > 2)
        for (i, l) in all.enumerated() {
            let first = i == 0 || all[i - 1].para != l.para
            #expect(abs(l.x - (first ? 0 : prefixes[l.para])) < 0.5)
        }
        // A larger font widens the indent with its own prefix advance.
        let big = TextStyle(size: 20, lineHeight: 26, family: .monospace, wrap: .wrap, wrapAnywhere: true).hangingIndentChars(4)
        let bigShaped = system.shape(text: "abcd" + String(repeating: "z", count: 40), style: big, maxWidth: 200, pixelScale: scale)
        let bigLines = system.visualLines(in: bigShaped)
        #expect(bigLines.count > 1)
        let bigPrefix = prefixWidth(system, "abcd", big)
        #expect(bigLines.dropFirst().allSatisfy { abs($0.originX - bigPrefix) < 0.5 })
        #expect(bigPrefix > prefixWidth(system, "abcd", mono()))
    }

    @Test("right-to-left paragraphs leave the right margin blank on continuation lines")
    func rtlMirrors() {
        let system = TextSystem()
        let word = "שלום עולם "
        let text = String(repeating: word, count: 8)
        var style = TextStyle(size: 14, lineHeight: 20, wrap: .wrap)
        style.direction = .rtl
        let hang: Float = 30
        let shaped = system.shape(text: text, style: style.hangingIndent(hang), maxWidth: 180, pixelScale: scale)
        let n = shaped.lineCount
        #expect(n > 1)
        for i in 0..<n {
            let right = shaped.lineOriginXPt(at: i) + shaped.lineAdvancePx(at: i) / scale
            let limit: Float = i == 0 ? 180 : 180 - hang
            #expect(right <= limit + 0.5)
        }
        let continuation = (1..<n).map { shaped.lineOriginXPt(at: $0) + shaped.lineAdvancePx(at: $0) / scale }
        #expect(continuation.contains { abs($0 - (180 - hang)) < 1 })
    }

    @Test("carets, hit-testing and selection follow continuation lines")
    func caretAndHitTest() throws {
        let system = TextSystem()
        let text = String(repeating: "q", count: 50)
        let shaped = system.shape(text: text, style: mono().hangingIndent(20), maxWidth: 160, pixelScale: scale)
        let visual = system.visualLines(in: shaped)
        let second = try #require(visual.dropFirst().first)
        let caret = system.caretRect(in: shaped, utf8Offset: second.utf8Start, upstream: false, pixelScale: scale)
        #expect(abs(caret.x - 20) < 0.01)
        let hit = system.hitTestUTF8Offset(in: shaped, localX: 1, localY: second.originY + 4, pixelScale: scale)
        #expect(hit == second.utf8Start)
        let rects = system.selectionRects(in: shaped, utf8Range: second.utf8Start..<(second.utf8Start + 2), pixelScale: scale)
        #expect(rects.first.map { abs($0.x - 20) < 0.01 } == true)
    }

    @Test("pretty wrapping and layout caches respect hanging indents")
    func cacheAndPretty() {
        let system = TextSystem()
        let text = String(repeating: "lorem ipsum ", count: 12)
        let body = TextStyle(size: 14, lineHeight: 20, wrap: .wrap)
        let a = system.shape(text: text, style: body.hangingIndent(10), maxWidth: 200, pixelScale: scale)
        let b = system.shape(text: text, style: body.hangingIndent(30), maxWidth: 200, pixelScale: scale)
        let la = system.visualLines(in: a)
        let lb = system.visualLines(in: b)
        #expect(la.count > 1 && lb.count > 1)
        #expect(la.dropFirst().allSatisfy { abs($0.originX - 10) < 0.01 })
        #expect(lb.dropFirst().allSatisfy { abs($0.originX - 30) < 0.01 })
        let again = system.shape(text: text, style: body.hangingIndent(10), maxWidth: 200, pixelScale: scale)
        #expect(system.visualLines(in: again).map(\.utf8End) == la.map(\.utf8End))
    }

    @Test("unwrapped, single-line, empty and oversized hanging indents stay sane")
    func edgeCases() {
        let system = TextSystem()
        var unwrapped = mono().hangingIndent(40)
        unwrapped.wrap = .noWrap
        let flat = system.shape(text: String(repeating: "w", count: 60) + "\nw", style: unwrapped, maxWidth: 100, pixelScale: scale)
        #expect(system.visualLines(in: flat).allSatisfy { $0.originX == 0 })
        let short = system.shape(text: "hi", style: mono().hangingIndentChars(5), maxWidth: 300, pixelScale: scale)
        #expect(system.visualLines(in: short).map(\.originX) == [0])
        let empty = system.shape(text: "", style: mono().hangingIndent(40), maxWidth: 300, pixelScale: scale)
        #expect(empty.lineCount == 1)
        let huge = system.shape(text: String(repeating: "m", count: 20), style: mono().hangingIndent(1e9), maxWidth: 100, pixelScale: scale)
        let hugeLines = system.visualLines(in: huge)
        #expect(hugeLines.count > 1)
        #expect(hugeLines.last?.utf8End == 20)
        #expect(hugeLines.allSatisfy { $0.utf8End > $0.utf8Start })
    }

    @Test("CSS export writes a hanging each-line text-indent")
    func cssExport() {
        var points: [HTMLCSSExporter.Decl] = []
        HTMLCSSExporter.text(text("logs").hangingIndent(64) as El<Int>, into: &points)
        #expect(points.contains(.init("text-indent", "64px hanging each-line")))
        var chars: [HTMLCSSExporter.Decl] = []
        HTMLCSSExporter.text(text("logs").hangingIndentChars(9) as El<Int>, into: &chars)
        #expect(chars.contains(.init("text-indent", "9ch hanging each-line")))
        var none: [HTMLCSSExporter.Decl] = []
        HTMLCSSExporter.text(text("logs") as El<Int>, into: &none)
        #expect(!none.contains { $0.property == "text-indent" })
    }

    @Test("a wrapped text node lays out continuation lines inside the indent at runtime")
    func runtimeTextNode() throws {
        struct S {}
        let logs = "web    | GET /health 200 OK served from cache in 2ms\napi    | POST /jobs 201 Created queued for worker"
        let rt = Runtime(state: S(), viewport: Vec2(240, 300), pixelScale: scale) { _, _ in
            text(logs).font(TextStyle(size: 13, lineHeight: 18, family: .monospace, wrap: .wrap, wrapAnywhere: true))
                .size(240, 300).hangingIndentChars(9)
        }
        _ = rt.frame(at: 0)
        let box = try #require(rt.nodeTextLayouts.values.first(where: { !$0.isInput })?.box)
        let font = TextStyle(size: 13, lineHeight: 18, family: .monospace)
        let prefixes = [prefixWidth(rt.textSystem, "web    | ", font), prefixWidth(rt.textSystem, "api    | ", font)]
        let all = lines(rt.textSystem, box.shaped, logs)
        #expect(all.count > 2)
        for (i, l) in all.enumerated() {
            let first = i == 0 || all[i - 1].para != l.para
            #expect(abs(l.x - (first ? 0 : prefixes[l.para])) < 0.5)
        }
    }
}
