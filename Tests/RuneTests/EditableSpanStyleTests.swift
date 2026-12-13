import Testing
@testable import Rune

@MainActor
@Suite("Font overrides in editable text")
struct EditableSpanStyleTests {
    private let font = TextStyle(size: 16, weight: 400).lh(22)

    @Test func acceptsElementFamiliesAndRuntimeNamesWithoutChangingShorthandInference() {
        let slot: Family = .monospace
        let name = ["Imported", "Face"].joined(separator: " ")
        let fragment = name.prefix(8)
        let field = textInput(key: "field", \TextEdit.self)
            .spanFamily(0..<1, slot)
            .spanFamily(1..<2, name)
            .spanFamilies([(2..<3, fragment)])
            .spanFamilies([(3..<4, Family.systemMono)])
            .spanFamilies([(4..<5, .sans)])
            .spanFamilies([])
        let projected = ElDisplayResolver.resolveInput(el: field, edit: TextEdit("abcde"))
        let families = projected.style.spanStyles.compactMap(\.spanFamily)
        #expect(families == [.mono, .named(name), .named("Imported"), .systemMono, .sans])
        #expect(SpanStyle(0, 1).fontFamily(slot) == SpanStyle(0, 1).family(.mono))
        #expect(SpanStyle(0, 1).fontFamily(fragment) == SpanStyle(0, 1).family("Imported"))
        #expect(SpanStyle(0, 1).family(Family.custom("  ")).spanFamily == nil)
    }

    @Test func projectOnlyEditorSafeStylesAcrossConcealmentSubstitutionAndComposition() throws {
        let style = SpanStyle(3, 10).family(.mono).feature("zero", 1).letterSpacing(0.5)
        let field = textInput(key: "field", \TextEdit.self)
            .font(font)
            .spanStyle(style.baselineOffset(5).lineHeightMode(.fontMetrics).expandLineHeight())
            .spanStyles([SpanStyle(1, 9).baselineOffset(3), SpanStyle(1, 2).family(.mono),
                         SpanStyle(13, 15).family(.mono), SpanStyle(11, 99).feature("liga", 0)])
        let source = "é-abcdefg-s"
        let empty = ElDisplayResolver.resolveInput(el: field, edit: TextEdit(""))
        #expect(empty.style.spanStyles.isEmpty)
        var edit = TextEdit(source).withConcealed([2..<3]).withReplacements([(4..<6, "◇")])
        edit.setCaret(8)
        _ = edit.applyIme(.preedit("日本語", cursorUTF8: 0..<9, clauses: []))
        let projected = ElDisplayResolver.resolveInput(el: field, edit: edit)
        let ranges = edit.mapRangeToDisplay(style.start, style.end)
        #expect(ranges.count >= 2)
        let expected = ranges.map { style.withRange($0.lowerBound, $0.upperBound) }
            + edit.mapRangeToDisplay(11, 12).map { SpanStyle($0).feature("liga", 0) }
        #expect(projected.style.spanStyles == expected)
        #expect(projected.renderedString == edit.display().text)
        #expect(projected.style.spanStyles.allSatisfy { $0.spanBaselineOffset == nil })
        #expect(style.heapBytes >= MemoryLayout<FontFeature>.stride)
        #expect(SpanStyle(0, 1).family("IBM Plex Mono").heapBytes >= 13)
    }

    @Test func insertionDeletionAndWrappingRetainProjectedParagraphStyles() throws {
        var edit = TextEdit("iiii 0\nsecond code 0 trailing words", multiline: true)
        let field = textInput(key: "field", \TextEdit.self).font(font)
            .spanFamily(0..<6, .mono).spanFamily(14..<20, "IBM Plex Mono")
        let system = TextSystem()
        for step in 0...2 {
            if step == 1 { edit.setCaret(0); edit.insert("é") }
            if step == 2 { edit.backspace() }
            let resolved = ElDisplayResolver.resolveInput(el: field, edit: edit, innerWidth: 88)
            let first = try #require(resolved.style.spanStyles.first)
            #expect(first.range == 0..<6 && first.spanFamily == .mono)
            #expect(resolved.style.spanStyles.count == 2)
            let shaped = system.shape(text: resolved.renderedString, spans: resolved.spans, pills: resolved.pills,
                                      style: resolved.style, maxWidth: resolved.maxWidthForShape,
                                      pixelScale: 1, emitGlyphs: false)
            #expect(shaped.lineCount >= 3)
            if step != 1 {
                let end = system.caretRect(in: shaped, utf8Offset: 6, upstream: true, pixelScale: 1)
                let mono = system.measure("iiii 0", style: font.mono(), maxWidth: nil, pixelScale: 1)
                #expect(abs(end.x - mono.x) < 1.5)
            }
        }
    }

    private struct Model {
        var edit = TextEdit("Use 'iiii 0' now")
        var mono = true
        var reveal = false
    }
    private final class Seen {
        var selection: [[Float]] = []
    }

    @Test(arguments: [false, true]) func mountedSelectionHitTestingClipboardAndMemo(_ native: Bool) throws {
        let seen = Seen()
        let f = font
        let rt = Runtime(state: Model(), viewport: Vec2(360, 44), pixelScale: 1) { state, cx in
            seen.selection = cx.fieldSelectionRects("single")
            let family: SpanFamily = state.mono ? .mono : .sans
            return memo("wrapper", deps: state.mono) {
                let input = textInput(key: "single", \Model.edit).singleLine().size(340, 32).font(f)
                return col().sizeFull().child(input.spanFamily(5..<11, family))
            }
        }
        let board = Clipboard(kind: .memory)
        rt.useClipboard(board)
        rt.setKeyPlatform(.linux)
        var time = 0.0
        func frame() {
            if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
            time += 1.0 / 60
        }
        frame()
        rt.update { _, tx in tx.focus("single") }
        frame()
        rt.update { state, _ in state.edit.setSelection(anchor: 5, focus: 11) }
        frame()
        frame()
        let rect = try #require(seen.selection.first)
        #expect(seen.selection.count == 1)
        let width = rt.textSystem.measure("iiii 0", style: font.mono(), maxWidth: nil, pixelScale: 1).x
        #expect(abs(rect[2] - width) < 1.5)
        let point = Vec2(rect[0] + rect[2] + 1, rect[1] + rect[3] / 2)
        rt.pointerDown(at: point, at: time)
        rt.pointerUp(at: point, at: time)
        frame()
        #expect(rt.state.edit.cursor >= 11)
        rt.update { state, _ in
            state.mono = false
            state.edit.setSelection(anchor: 5, focus: 11)
        }
        frame()
        frame()
        let plain = try #require(seen.selection.first)
        #expect(plain[2] < rect[2] - 2)
        #expect(rt.keyDown(KeyEvent(key: .command("c"), mods: Mods(ctrl: true)), at: time))
        frame()
        #expect(board.readRich(sanitizeUntrustedHTML: false).content.text == "iiii 0")
        #expect(rt.state.edit.text == "Use 'iiii 0' now")
        #expect(rt.keyDown(KeyEvent(key: .command("x"), mods: Mods(ctrl: true)), at: time))
        frame()
        #expect(board.readRich(sanitizeUntrustedHTML: false).content.text == "iiii 0")
        #expect(rt.state.edit.text == "Use '' now")
    }

    @Test(arguments: [false, true]) func secureBuilderOrderAndRevealToggle(_ builder: Bool) throws {
        let f = font
        var initial = Model()
        if !builder { initial.edit.isSecure = true }
        let rt = Runtime(state: initial, viewport: Vec2(350, 64)) { state, _ in
            let style = SpanStyle(5, 11).family(.mono).baselineOffset(4)
            let input = textInput(key: "field", \Model.edit).font(f).sizeFull()
            if builder { return input.spanStyle(style).secure().revealed(state.reveal) }
            return input.spanStyle(style)
        }
        for step in 0...2 {
            rt.update { state, _ in
                state.reveal = step == 1
                if !builder { state.edit.isRevealed = state.reveal }
            }
            _ = rt.renderFrame(at: Double(step) / 60)
            let field = try #require(rt.flatNodes.first { $0.key == "field" })
            let resolved = ElDisplayResolver.resolveInput(el: field.el, edit: rt.state.edit)
            let expected: [SpanStyle] = step == 1 ? [SpanStyle(5, 11).family(.mono)] : []
            #expect(field.el.textStyle.spanStyles == expected)
            #expect(resolved.style.spanStyles == expected)
            #expect((resolved.renderedString == rt.state.edit.text) == (step == 1))
        }
    }
}
