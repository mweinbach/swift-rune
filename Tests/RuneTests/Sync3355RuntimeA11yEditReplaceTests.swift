import Foundation
import Testing
@testable import Rune

// Port of upstream `crates/rune/src/runtime/selection/replace_tests.rs` (17b7cc5ac): range
// replacement text drawn in place of model bytes (`El.replaceRange` / `El.replaceRanges`) and
// byte-order LTR drawing (`El.textByteOrder`).

@Suite("Upstream Sync 3355 Runtime A11yEdit: El.replaceRanges + byte order (17b7cc5ac)")
struct Sync3355RuntimeA11yEditReplaceTests {
    struct ReplaceApp {
        var edit: TextEdit
        var conceal: [Range<Int>] = []
        var replacements: [(Range<Int>, String)]
        var spans: [RichSpan] = []
        var byteOrder = false
        var rtlParent = false
        var singleLine = false

        init(_ text: String, _ replacements: [(Range<Int>, String)]) {
            edit = TextEdit(text)
            self.replacements = replacements
        }
    }

    static func replaceView(_ s: ReplaceApp, _ cx: inout Cx<ReplaceApp>) -> El<ReplaceApp> {
        var inp = textInput(key: "field", \ReplaceApp.edit)
            .font(TextStyle(size: 15, weight: 400))
            .autofocus()
        if !s.conceal.isEmpty { inp = inp.conceal(s.conceal) }
        if !s.replacements.isEmpty { inp = inp.replaceRanges(s.replacements) }
        if !s.spans.isEmpty { inp = inp.decorations(s.spans) }
        if s.byteOrder { inp = inp.textByteOrder(true) }
        inp = s.singleLine ? inp.singleLine() : inp.wFull()
        var root: El<ReplaceApp> = col().size(360, 240)
        if s.rtlParent { root = root.dir(.rtl) }
        return root.child(inp)
    }

    static func runtime(_ app: ReplaceApp, viewport: Vec2 = Vec2(360, 240)) -> Runtime<ReplaceApp> {
        let rt = Runtime(state: app, viewport: viewport, pixelScale: 1, systemDark: true) { s, cx in
            replaceView(s, &cx)
        }
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0.016)
        return rt
    }

    static func press(_ rt: Runtime<ReplaceApp>, _ key: Key, mods: Mods = .none, at t: inout Double) {
        t += 0.016
        _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: t)
        _ = rt.frame(at: t)
    }

    static func click(_ rt: Runtime<ReplaceApp>, _ x: Float, _ y: Float, at t: inout Double) {
        t += 0.6
        rt.pointerDown(at: Vec2(x, y), at: t)
        rt.pointerUp(at: Vec2(x, y), at: t + 0.01)
        t += 0.016
        _ = rt.frame(at: t)
    }

    @Test("replaceRanges measures at replacement width and preserves model text")
    func replaceRangesMeasuresAtReplacementWidthAndPreservesModelText() throws {
        struct Pair {
            var literal = TextEdit("aNULb")
            var replaced = TextEdit(#"a\x00b"#)
        }
        let rt = Runtime(state: Pair(), viewport: Vec2(320, 120), pixelScale: 1, systemDark: true) { _, _ in
            let st = TextStyle(size: 15, weight: 400)
            return col().size(320, 120)
                .child(textInput(key: "literal", \Pair.literal).font(st).singleLine())
                .child(textInput(key: "replaced", \Pair.replaced).font(st).singleLine().replaceRange(1..<5, "NUL"))
        }
        _ = rt.frame(at: 0)
        let litR = try #require(A11yEditHarness.rect(rt, "literal"))
        let repR = try #require(A11yEditHarness.rect(rt, "replaced"))
        #expect(abs(litR[2] - repR[2]) < 0.5, "replaced width must match literal replacement width: lit=\(litR), rep=\(repR)")
        #expect(rt.state.replaced.text == #"a\x00b"#)
        let (resolved, _) = try #require(A11yEditHarness.resolved(rt, "replaced"))
        #expect(resolved.renderedString == "aNULb")
    }

    @Test("replaceRanges caret stepping over touching replacements and view override isolation")
    func replaceRangesCaretSteppingTouchingAndViewOverrideIsolation() {
        var app = ReplaceApp(#"a\x0d\x0ab"#, [(1..<5, "CR"), (5..<9, "LF")])
        app.edit.setCaret(0)
        let rt = Self.runtime(app)
        var t = 0.016

        // Step Right across 'a', "CR", "LF", 'b'.
        var stops = [rt.state.edit.cursor]
        for _ in 0..<4 {
            Self.press(rt, .arrowRight, at: &t)
            stops.append(rt.state.edit.cursor)
        }
        #expect(stops == [0, 1, 5, 9, 10])

        // Step Left back across 'b', "LF", "CR", 'a'.
        var back = [rt.state.edit.cursor]
        for _ in 0..<4 {
            Self.press(rt, .arrowLeft, at: &t)
            back.append(rt.state.edit.cursor)
        }
        #expect(back == [10, 9, 5, 1, 0])

        // View-only El.replaceRanges must not leak overrides onto the app-owned TextEdit.
        #expect(rt.state.edit.replacements.isEmpty)
    }

    @Test("replaceRanges hit-testing snaps to edges and double-click selects the atomic unit")
    func replaceRangesHitTestingSnapsToEdgesAndDoubleClickSelectsAtomicUnit() throws {
        let rt = Self.runtime(ReplaceApp(#"a \x00 b"#, [(2..<6, "NUL")]))
        var t = 0.016
        let rect = try #require(A11yEditHarness.rect(rt, "field"))
        let midY = rect[1] + 8

        // Measure caret x before and after "NUL" (model bytes 2 and 6).
        rt.update(at: t) { s, tx in s.edit.setCaret(2); tx.instant() }
        t += 0.016
        _ = rt.frame(at: t)
        let xStart = try #require(A11yEditHarness.caret(rt, "field"))[0]
        rt.update(at: t) { s, tx in s.edit.setCaret(6); tx.instant() }
        t += 0.016
        _ = rt.frame(at: t)
        let xEnd = try #require(A11yEditHarness.caret(rt, "field"))[0]
        #expect(xEnd > xStart + 8, "NUL label must have visible width: \(xStart)..\(xEnd)")

        // Single click near left quarter of "NUL" snaps to model start (2).
        Self.click(rt, xStart + (xEnd - xStart) * 0.15, midY, at: &t)
        #expect(rt.state.edit.cursor == 2, "left edge click on NUL must snap to model start 2")

        // Single click near right quarter of "NUL" snaps to model end (6).
        Self.click(rt, xStart + (xEnd - xStart) * 0.85, midY, at: &t)
        #expect(rt.state.edit.cursor == 6, "right edge click on NUL must snap to model end 6")

        // Double click in the middle of "NUL" selects the entire model range 2..6 atomically.
        let midX = (xStart + xEnd) * 0.5
        t += 0.6
        rt.pointerDown(at: Vec2(midX, midY), at: t)
        rt.pointerUp(at: Vec2(midX, midY), at: t + 0.01)
        rt.pointerDown(at: Vec2(midX, midY), at: t + 0.05)
        rt.pointerUp(at: Vec2(midX, midY), at: t + 0.06)
        t += 0.1
        _ = rt.frame(at: t)
        #expect(rt.state.edit.selectedUTF8Range == 2..<6, "double-click on NUL must select raw model range 2..6")
        #expect(rt.state.edit.selectedText == #"\x00"#)
    }

    @Test("replaceRanges selection, styled spans and copy preserve model bytes")
    func replaceRangesSelectionStyledSpansAndCopyPreserveModelBytes() throws {
        var app = ReplaceApp(#"a\x00b"#, [(1..<5, "NUL")])
        app.spans = [RichSpan(1..<5).color(.white)]
        app.edit.setSelection(anchor: 1, focus: 5)
        let rt = Self.runtime(app, viewport: Vec2(360, 120))

        // Styled span on model 1..5 must be mapped onto display 1..4 ("NUL").
        let (resolved, _) = try #require(A11yEditHarness.resolved(rt, "field"))
        #expect(resolved.renderedString == "aNULb")
        // Swift flattens spans into text runs: the white run is exactly the drawn "NUL" (display 1..4).
        let spans = resolved.spans ?? []
        #expect(spans.contains { $0.text == "NUL" && $0.color == .white }, "span on model 1..5 must map onto display 1..4: \(spans)")

        // Selection rect covers "NUL" with positive width.
        let boxes = A11yEditHarness.selectionBoxes(rt, "field")
        #expect(boxes.count == 1)
        #expect((boxes.first?.z ?? 0) > 8, "selection box over NUL must have positive width: \(boxes)")

        // Cmd/Ctrl+C copies the original model bytes ("\x00"), NOT "NUL".
        var t = 0.016
        Self.press(rt, .command("c"), mods: A11yEditHarness.primaryMods, at: &t)
        #expect((rt.copyRequest ?? rt.clipboard.text) == #"\x00"#)
    }

    @Test("replaceRanges composes with conceal and accessibility exposes display text")
    func replaceRangesComposesWithConcealAndAccessibilityExposesDisplayText() throws {
        var app = ReplaceApp(#"**\x00**"#, [(2..<6, "NUL")])
        app.conceal = [0..<2, 6..<8]
        app.edit.setSelection(anchor: 2, focus: 6)
        let rt = Self.runtime(app, viewport: Vec2(360, 120))

        let tree = rt.accessibilitySnapshot()
        let field = try #require(A11yEditHarness.a11yNode(tree, id: "field"))
        #expect(field.value == "NUL", "accessibility must expose composed display text")
        #expect(field.textSelection == [0, 0, 0, 3])

        // A reader's selection over display 0..3 selects model 2..6 (or outer 8).
        #expect(rt.accessibilitySelectText("field", range: 0..<3, at: 0.05))
        _ = rt.frame(at: 0.066)
        #expect(rt.state.edit.selectedUTF8Range.lowerBound == 2)
        #expect(rt.state.edit.selectedUTF8Range.upperBound >= 6)
    }

    @Test("textByteOrder draws RLO and mixed bidi strictly LTR with caret and hit parity")
    func replaceTextByteOrderDrawsRloAndMixedBidiStrictlyLtrWithCaretAndHitParity() throws {
        // 1. Static text element with U+202E RLO inside an RTL container stays strictly LTR.
        let staticRt = Runtime(state: 0, viewport: Vec2(360, 120), pixelScale: 1, systemDark: true) { _, _ in
            col().size(360, 120).dir(.rtl).child(
                text("abc\u{202E}def").key("static_bo").font(TextStyle(size: 15, weight: 400)).textByteOrder(true)
            )
        }
        _ = staticRt.frame(at: 0)
        let staticNode = try #require(staticRt.flatNodes.first { $0.key == "static_bo" })
        #expect(stepDirection(parent: .rtl, el: staticNode.el, state: 0).flow == .ltr)

        // 2. Editable textInput with mixed Latin + Hebrew + U+202E inside an RTL parent.
        let sample = "ab\u{202E}cd שלום xy"
        var app = ReplaceApp(sample, [])
        app.byteOrder = true
        app.rtlParent = true
        app.edit.setCaret(0)
        let rt = Self.runtime(app, viewport: Vec2(360, 160))
        var t = 0.016

        var caretXs: [Float] = []
        var offsets: [Int] = []
        for _ in 0...sample.unicodeScalars.count {
            caretXs.append(try #require(A11yEditHarness.caret(rt, "field"))[0])
            offsets.append(rt.state.edit.cursor)
            Self.press(rt, .arrowRight, at: &t)
        }

        // Offsets advance monotonically in strict UTF-8 byte order (never reversed by U+202E or Hebrew).
        #expect(zip(offsets, offsets.dropFirst()).allSatisfy { $0 < $1 }, "byte-order Right arrow must advance strictly in logical byte order: \(offsets)")
        #expect(offsets.last == sample.utf8.count)

        // Visual caret x is monotonically non-decreasing left-to-right across the entire string.
        #expect(zip(caretXs, caretXs.dropFirst()).allSatisfy { $1 >= $0 - 0.5 }, "byte-order visual caret x must never jump left on RTL or U+202E: \(caretXs)")
        #expect((caretXs.last ?? 0) > caretXs[0] + 20, "caret must traverse full positive LTR width: \(caretXs)")

        // Mouse hit-test on 'c' and 'd' (after U+202E) places caret in logical byte order (c before d).
        let rect = try #require(A11yEditHarness.rect(rt, "field"))
        let cByte = sample.utf8.distance(from: sample.utf8.startIndex, to: sample.firstIndex(of: "c")!.samePosition(in: sample.utf8)!)
        let dByte = sample.utf8.distance(from: sample.utf8.startIndex, to: sample.firstIndex(of: "d")!.samePosition(in: sample.utf8)!)
        let cIdx = try #require(offsets.firstIndex(of: cByte))
        let dIdx = try #require(offsets.firstIndex(of: dByte))
        #expect(caretXs[cIdx] < caretXs[dIdx], "c must draw strictly left of d despite U+202E")

        let midY = rect[1] + 8
        Self.click(rt, caretXs[cIdx] + 1, midY, at: &t)
        #expect(rt.state.edit.cursor == cByte)
        Self.click(rt, caretXs[dIdx] + 1, midY, at: &t)
        #expect(rt.state.edit.cursor == dByte)
    }
}
