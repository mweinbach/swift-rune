import Foundation
import Testing
@testable import Rune

// Port of upstream `crates/rune/src/runtime/selection/conceal_tests.rs` (226090a5e): `El.conceal`
// on a `textInput` hides byte ranges from layout, caret stops, hit-testing and accessibility while
// the model text, copy and editing keep every byte.

/// Shared harness for the runtime display-transform ports (conceal / replace / line widgets).
enum A11yEditHarness {
    static var primaryMods: Mods {
        RuneTestKey.primaryMods()
    }

    static func rect<S>(_ rt: Runtime<S>, _ key: String) -> [Float]? {
        rt.elements().first { $0.key == key }?.rect
    }

    static func caret<S>(_ rt: Runtime<S>, _ key: String) -> [Float]? {
        rt.elements().first { $0.key == key }?.caret
    }

    static func a11yNode(_ node: AccessibilityNode, id: String) -> AccessibilityNode? {
        if node.id == id { return node }
        for child in node.children {
            if let hit = a11yNode(child, id: id) { return hit }
        }
        return nil
    }

    static func a11yNode(_ node: AccessibilityNode, where pred: (AccessibilityNode) -> Bool) -> AccessibilityNode? {
        if pred(node) { return node }
        for child in node.children {
            if let hit = a11yNode(child, where: pred) { return hit }
        }
        return nil
    }

    /// The field's resolved input as its paint/layout sees it: El display transforms applied.
    static func resolved<S>(_ rt: Runtime<S>, _ key: String) -> (ElResolvedInput, TextEdit)? {
        guard let node = rt.flatNodes.first(where: { $0.key == key }),
              let lens = node.el.handlers.editLens else { return nil }
        let edit = node.el.withEditDisplayOverrides(lens.get(rt.state))
        let pad = node.el.layout.padding
        let inner = max(0, node.targetRect.width - pad.left - pad.right)
        return (ElDisplayResolver.resolveInput(el: node.el, edit: edit, innerWidth: inner, pxScale: rt.pixelScale), edit)
    }

    /// Selection highlight boxes (points, text-local) the field paints, as `Cx::field_selection_rects` reads them.
    static func selectionBoxes<S>(_ rt: Runtime<S>, _ key: String) -> [SIMD4<Float>] {
        guard let (resolved, edit) = resolved(rt, key) else { return [] }
        var shaped = rt.textSystem.shape(
            text: resolved.renderedString,
            spans: resolved.spans,
            pills: resolved.pills,
            style: resolved.style,
            maxWidth: resolved.maxWidthForShape,
            pixelScale: rt.pixelScale,
            emitGlyphs: false
        )
        if !resolved.lineWidgets.isEmpty {
            shaped = shaped.withLineWidgetGaps(resolved.lineWidgets, scale: rt.pixelScale).shaped
        }
        return rt.textSystem.selectionRects(in: shaped, utf8Range: resolved.selectionRange(for: edit), pixelScale: rt.pixelScale)
    }
}

@Suite("Upstream Sync 3355 Runtime A11yEdit: El.conceal (226090a5e)")
struct Sync3355RuntimeA11yEditConcealTests {
    struct FieldApp {
        var edit: TextEdit
        var conceal: [Range<Int>]
        var spans: [RichSpan] = []
        var singleLine = false

        init(_ text: String, _ conceal: [Range<Int>]) {
            edit = TextEdit(text)
            self.conceal = conceal
        }
    }

    static func fieldView(_ s: FieldApp, _ cx: inout Cx<FieldApp>) -> El<FieldApp> {
        var inp = textInput(key: "field", \FieldApp.edit)
            .font(TextStyle(size: 15, weight: 400))
            .autofocus()
            .conceal(s.conceal)
        if !s.spans.isEmpty {
            inp = inp.decorations(s.spans)
        }
        inp = s.singleLine ? inp.singleLine() : inp.wFull()
        return col().size(320, 240).child(inp)
    }

    static func runtime(_ app: FieldApp, viewport: Vec2 = Vec2(320, 240)) -> Runtime<FieldApp> {
        let rt = Runtime(state: app, viewport: viewport, pixelScale: 1, systemDark: true) { s, cx in
            fieldView(s, &cx)
        }
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0.016)
        return rt
    }

    static func press(_ rt: Runtime<FieldApp>, _ key: Key, mods: Mods = .none, at t: inout Double) {
        t += 0.016
        _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: t)
        _ = rt.frame(at: t)
    }

    static func click(_ rt: Runtime<FieldApp>, _ x: Float, _ y: Float, at t: inout Double) {
        t += 0.4
        rt.pointerDown(at: Vec2(x, y), at: t)
        rt.pointerUp(at: Vec2(x, y), at: t + 0.01)
        t += 0.016
        _ = rt.frame(at: t)
    }

    @Test("conceal takes zero advance width and preserves model text")
    func concealTakesZeroAdvanceWidthAndPreservesModelText() throws {
        struct Pair {
            var plain = TextEdit("bold")
            var masked = TextEdit("**bold**")
        }
        let rt = Runtime(state: Pair(), viewport: Vec2(320, 120), pixelScale: 1, systemDark: true) { _, _ in
            let st = TextStyle(size: 15, weight: 400)
            return col().size(320, 120)
                .child(textInput(key: "plain", \Pair.plain).font(st).singleLine())
                .child(textInput(key: "masked", \Pair.masked).font(st).singleLine().conceal([0..<2, 6..<8]))
        }
        _ = rt.frame(at: 0)
        let plainR = try #require(A11yEditHarness.rect(rt, "plain"))
        let maskedR = try #require(A11yEditHarness.rect(rt, "masked"))
        #expect(abs(plainR[2] - maskedR[2]) < 0.5, "plain=\(plainR), masked=\(maskedR)")
        #expect(rt.state.masked.text == "**bold**")
        // What's laid out is the visible text alone, at the plain text's width.
        let (resolved, _) = try #require(A11yEditHarness.resolved(rt, "masked"))
        #expect(resolved.renderedString == "bold")
        let plainW = rt.textSystem.measure("bold", style: resolved.style, maxWidth: nil, pixelScale: 1).x
        let maskedW = rt.textSystem.measure(resolved.renderedString, style: resolved.style, maxWidth: nil, pixelScale: 1).x
        #expect(abs(plainW - maskedW) < 0.5)
    }

    @Test("conceal caret navigation steps over hidden ranges and Up/Down never traps")
    func concealCaretNavigationStepsOverHiddenRangesAndUpDownNeverTraps() {
        var app = FieldApp("line1\n**bold**\nline3", [6..<8, 12..<14])
        app.edit.setCaret(0)
        let rt = Self.runtime(app)
        var t = 0.016

        // Move Down from line1 col 0 -> start of **bold** (byte 8, before b).
        Self.press(rt, .arrowDown, at: &t)
        #expect(rt.state.edit.cursor == 8)

        // Step Right 4 times across "bold" -> lands at outer edge 14 (after closing **).
        for _ in 0..<4 {
            Self.press(rt, .arrowRight, at: &t)
            #expect(rt.state.edit.cursor != 7, "must never rest inside opening **")
            #expect(rt.state.edit.cursor != 13, "must never rest inside closing **")
        }
        #expect(rt.state.edit.cursor == 14)

        // Typing at outer edge lands outside the closing **.
        Self.press(rt, .text("!"), at: &t)
        #expect(rt.state.edit.text == "line1\n**bold**!\nline3")

        // View-only El.conceal must not leak stale ranges onto the app-owned TextEdit.
        #expect(rt.state.edit.concealed.isEmpty)
    }

    @Test("conceal mouse click at line end lands at outer edge after hidden markers")
    func concealMouseClickAtLineEndLandsAtOuterEdgeAfterHiddenMarkers() throws {
        let rt = Self.runtime(FieldApp("**bold**", [0..<2, 6..<8]))
        var t = 0.016
        let rect = try #require(A11yEditHarness.rect(rt, "field"))

        // Click well past the right end of "bold" on line 0.
        let endX = rect[0] + rect[2] - 8
        let midY = rect[1] + 8
        Self.click(rt, endX, midY, at: &t)
        #expect(rt.state.edit.cursor == 8, "click past end of **bold** must land after closing **")

        Self.press(rt, .text("!"), at: &t)
        #expect(rt.state.edit.text == "**bold**!")

        // Click at the very start of the line -> never trapped inside opening ** (byte 1).
        Self.click(rt, rect[0] + 0.5, midY, at: &t)
        #expect(rt.state.edit.cursor != 1)
        #expect(rt.state.edit.cursor == 0 || rt.state.edit.cursor == 2)
    }

    @Test("conceal selection rects match visible width and copy preserves model text")
    func concealSelectionRectsMatchVisibleWidthAndCopyPreservesModelText() {
        func measureSel(_ conceal: [Range<Int>]) -> (Runtime<FieldApp>, [SIMD4<Float>]) {
            var app = FieldApp("a**bold**c", conceal)
            app.edit.setSelection(anchor: 0, focus: 10)
            let rt = Self.runtime(app, viewport: Vec2(320, 120))
            return (rt, A11yEditHarness.selectionBoxes(rt, "field"))
        }

        let (rt, concealedBoxes) = measureSel([1..<3, 7..<9])
        #expect(concealedBoxes.count == 1)
        let (_, plainBoxes) = measureSel([])
        #expect(plainBoxes.count == 1)
        if let concealedW = concealedBoxes.first?.z, let plainW = plainBoxes.first?.z {
            #expect(concealedW < plainW - 5, "concealed selection width \(concealedW) must be narrower than full \(plainW)")
        }

        // Cmd/Ctrl+C copies the real model text including concealed markers.
        var t = 0.016
        Self.press(rt, .command("c"), mods: A11yEditHarness.primaryMods, at: &t)
        #expect((rt.copyRequest ?? rt.clipboard.text) == "a**bold**c")
    }

    @Test("conceal accessibility omits hidden bytes and maps selection round trip")
    func concealAccessibilityOmitsHiddenBytesAndMapsSelectionRoundTrip() throws {
        var app = FieldApp("### Decisions", [0..<4])
        app.edit.setSelection(anchor: 4, focus: 13)
        let rt = Self.runtime(app, viewport: Vec2(320, 120))

        let tree = rt.accessibilitySnapshot()
        let field = try #require(A11yEditHarness.a11yNode(tree, id: "field"))
        #expect(field.value == "Decisions", "accessible value must omit concealed prefix")
        // Upstream exposes the selection on the field's TextRun child; Swift carries it on the
        // field as `[node, anchor, node, focus]` over the exposed value.
        #expect(field.textSelection == [0, 0, 0, 9])

        // A reader's selection over display chars 0..3 ("Dec") maps to model bytes 4..7.
        #expect(rt.accessibilitySelectText("field", range: 0..<3, at: 0.05))
        _ = rt.frame(at: 0.066)
        #expect(rt.state.edit.selectedUTF8Range == 4..<7)
        #expect(rt.state.edit.selectedText == "Dec")
    }

    @Test("conceal whole lines (code folding) takes no height and preserves body on edit")
    func concealWholeLinesCodeFoldingTakesNoHeightAndPreservesBodyOnEdit() throws {
        let src = "fn f() {\n    body1\n    body2\n}\ntail"
        let fold = "fn f() {\n".utf8.count..<"fn f() {\n    body1\n    body2\n}\n".utf8.count
        let rt = Self.runtime(FieldApp(src, [fold]))
        var t = 0.016
        let foldedH = try #require(A11yEditHarness.rect(rt, "field"))[3]

        // Unfold: height grows to fit all 5 lines.
        rt.update(at: t) { s, tx in s.conceal.removeAll(); tx.instant() }
        t += 0.016
        _ = rt.frame(at: t)
        let fullH = try #require(A11yEditHarness.rect(rt, "field"))[3]
        #expect(foldedH < fullH * 0.6, "folded height \(foldedH) must be much smaller than full \(fullH)")

        // Fold again, click on line 1 ("tail"), type "!", verify body is untouched.
        rt.update(at: t) { s, tx in s.conceal = [fold]; tx.instant() }
        t += 0.016
        _ = rt.frame(at: t)
        let rect = try #require(A11yEditHarness.rect(rt, "field"))
        let tailY = rect[1] + foldedH * 0.75
        Self.click(rt, rect[0] + 1, tailY, at: &t)
        #expect(rt.state.edit.cursor == fold.upperBound, "click on tail start lands at model fold.end")
        Self.press(rt, .text("!"), at: &t)
        #expect(rt.state.edit.text == "fn f() {\n    body1\n    body2\n}\n!tail")
    }

    @Test("conceal works with spans and IME preedit")
    func concealWorksWithSpansAndImePreedit() throws {
        var app = FieldApp("**bold** end", [0..<2, 6..<8])
        app.spans = [RichSpan(0..<8).color(.white)]
        app.edit.setCaret(8)
        _ = app.edit.applyIme(.preedit("日本", cursorUTF8: 0..<6, clauses: []))
        let rt = Self.runtime(app, viewport: Vec2(320, 120))
        let (resolved, _) = try #require(A11yEditHarness.resolved(rt, "field"))
        #expect(resolved.renderedString == "bold日本 end")
        // Caret rect is computed without panic and sits inside the field.
        let el = try #require(rt.elements().first { $0.key == "field" })
        let caret = try #require(el.caret, "caret rect during IME preedit with conceal")
        #expect(caret[0] > el.rect[0] && caret[0] < el.rect[0] + el.rect[2])
    }
}
