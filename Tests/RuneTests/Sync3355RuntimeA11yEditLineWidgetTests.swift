import Foundation
import Testing
@testable import Rune

// Port of upstream `crates/rune/src/runtime/tests/line_widget.rs` (8f48c9eb7): headless Runtime
// tests for `El.lineWidget` full-width block widgets in a `textInput`.

@Suite("Upstream Sync 3355 Runtime A11yEdit: El.lineWidget (8f48c9eb7)")
struct Sync3355RuntimeA11yEditLineWidgetTests {
    static let widgetBg = Color(r: 0.2, g: 0.4, b: 0.7, a: 1.0)
    static let btnBg = Color(r: 0.8, g: 0.3, b: 0.2, a: 1.0)

    static func bodyStyle() -> TextStyle {
        TextStyle(size: 14, weight: 400, lineHeight: 20)
    }

    static func rect<S>(_ rt: Runtime<S>, _ key: String) -> [Float]? {
        A11yEditHarness.rect(rt, key)
    }

    static func sendKey<S>(_ rt: Runtime<S>, _ key: Key, mods: Mods = .none, at t: inout Double) {
        t += 1.0 / 60.0
        _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: t)
        _ = rt.frame(at: t)
    }

    static func click<S>(_ rt: Runtime<S>, _ x: Float, _ y: Float, at t: inout Double) {
        t += 0.6
        rt.pointerDown(at: Vec2(x, y), at: t)
        rt.pointerUp(at: Vec2(x, y), at: t + 0.01)
        t += 1.0 / 60.0
        _ = rt.frame(at: t)
    }

    @Test("lineWidget reserves a gap, shifts lines and mounts the child at the exact rect")
    func lineWidgetReservesGapShiftsLinesAndMountsChildAtExactRect() throws {
        struct S {
            var edit = TextEdit("alpha\nbeta\ngamma")
            var withWidgets: Bool
        }
        let line1Byte = 6
        let line2Byte = 11
        func view(_ s: S) -> El<S> {
            var field = textInput(key: "field", \S.edit).font(Self.bodyStyle()).w(300).p(10)
            if s.withWidgets {
                field = field
                    .lineWidget(at: 0, height: 80, child: el().key("w0").bg(Self.widgetBg))
                    .lineWidget(at: line1Byte, height: 48, child: el().key("w1").bg(Self.btnBg))
            }
            return col().key("root").p(12).child(field)
        }

        for scale: Float in [1, 2] {
            let plain = Runtime(state: S(withWidgets: false), viewport: Vec2(400, 400), pixelScale: scale, systemDark: true) { s, _ in view(s) }
            _ = plain.frame(at: 0)
            let plainField = try #require(Self.rect(plain, "field"))
            let plainL0 = try #require(plain.textLine("field", byteOffset: 0))
            let plainL1 = try #require(plain.textLine("field", byteOffset: line1Byte))
            let plainL2 = try #require(plain.textLine("field", byteOffset: line2Byte))

            let rt = Runtime(state: S(withWidgets: true), viewport: Vec2(400, 400), pixelScale: scale, systemDark: true) { s, _ in view(s) }
            _ = rt.frame(at: 0)
            let field = try #require(Self.rect(rt, "field"))
            let l0 = try #require(rt.textLine("field", byteOffset: 0))
            let l1 = try #require(rt.textLine("field", byteOffset: line1Byte))
            let l2 = try #require(rt.textLine("field", byteOffset: line2Byte))
            let w0 = try #require(Self.rect(rt, "w0"), "w0 mounted")
            let w1 = try #require(Self.rect(rt, "w1"), "w1 mounted")

            // Line 0 stays in place; line 1 shifts by +80; line 2 shifts by +128.
            #expect(abs(l0.rect[1] - plainL0.rect[1]) < 0.5, "scale \(scale): l0 y unchanged")
            #expect(abs(l1.rect[1] - (plainL1.rect[1] + 80)) < 0.5, "scale \(scale): l1 shifted by 80")
            #expect(abs(l2.rect[1] - (plainL2.rect[1] + 128)) < 0.5, "scale \(scale): l2 shifted by 128")
            #expect(abs(field[3] - (plainField[3] + 128)) < 0.5, "scale \(scale): field grew by 128")

            // Widgets occupy the exact full-width content box immediately below their anchor lines.
            let contentX = field[0] + 10
            let contentW = field[2] - 20
            #expect(abs(w0[0] - contentX) < 0.5 && abs(w0[2] - contentW) < 0.5, "w0 full width: \(w0)")
            #expect(abs(w0[1] - (l0.rect[1] + l0.rect[3])) < 0.5 && abs(w0[3] - 80) < 0.5, "w0 y/h: \(w0) l0=\(l0.rect)")
            #expect(abs(w1[0] - contentX) < 0.5 && abs(w1[2] - contentW) < 0.5, "w1 full width: \(w1)")
            #expect(abs(w1[1] - (l1.rect[1] + l1.rect[3])) < 0.5 && abs(w1[3] - 48) < 0.5, "w1 y/h: \(w1) l1=\(l1.rect)")

            // Text model and accessible value are completely unchanged.
            #expect(rt.state.edit.text == "alpha\nbeta\ngamma")
            #expect(rt.state.edit.historyLen() == (0, 0))
            func a11yValue<T>(_ r: Runtime<T>) -> String? {
                A11yEditHarness.a11yNode(r.accessibilitySnapshot()) {
                    $0.role == .multilineTextInput || $0.role == .textInput
                }?.value
            }
            #expect(a11yValue(rt) == a11yValue(plain))

            // A steady frame keeps the widgets where they are (upstream also checks PaintKeep
            // mismatches, which Swift's reference painter has no counter for).
            _ = rt.frame(at: 1.0 / 60.0)
            #expect(Self.rect(rt, "w1") == w1)
        }
    }

    @Test("lineWidget pointer clicks reach the child and hit-test lines below the gap")
    func lineWidgetPointerClicksReachChildAndHitTestLinesBelowGap() throws {
        struct S {
            var edit = TextEdit("first line\nsecond line\nthird line")
            var clicks = 0
        }
        let doc = "first line\nsecond line\nthird line"
        let line1Start = 11
        let line2Start = 23
        let rt = Runtime(state: S(), viewport: Vec2(400, 320), pixelScale: 1, systemDark: true) { _, _ in
            let btn = el().key("wbtn").w(80).h(32).bg(Self.btnBg)
                .onClick { (s: inout S) in s.clicks += 1 }
                .child(text("Action").font(Self.bodyStyle()))
            let widget = row().key("widget").bg(Self.widgetBg).p(8).child(btn)
            let field = textInput(key: "field", \S.edit).font(Self.bodyStyle()).w(300).p(8)
                .lineWidget(at: 0, height: 90, child: widget)
            return col().key("root").p(10).child(field)
        }
        _ = rt.frame(at: 0)
        var t = 0.0

        let l0 = try #require(rt.textLine("field", byteOffset: 0)).rect
        let l1 = try #require(rt.textLine("field", byteOffset: line1Start)).rect
        let l2 = try #require(rt.textLine("field", byteOffset: line2Start)).rect
        let widgetR = try #require(Self.rect(rt, "widget"))
        let btnR = try #require(Self.rect(rt, "wbtn"))

        // 1. Click on line 0 places caret on line 0.
        Self.click(rt, l0[0] + 18, l0[1] + l0[3] * 0.5, at: &t)
        let caretOnL0 = rt.state.edit.cursor
        #expect(caretOnL0 > 0 && caretOnL0 < line1Start, "caret on line 0: \(caretOnL0)")

        // 2. Hovering text shows I-beam; hovering the widget gap shows a non-Text cursor.
        rt.pointerMove(to: Vec2(l0[0] + 10, l0[1] + l0[3] * 0.5), at: t + 0.01)
        #expect(rt.currentCursor() == .text)
        rt.pointerMove(to: Vec2(widgetR[0] + widgetR[2] - 12, widgetR[1] + widgetR[3] * 0.5), at: t + 0.02)
        #expect(rt.currentCursor() != .text, "widget gap must not show I-beam text cursor")

        // 3. Clicking the button inside the widget fires its handler and leaves caret untouched.
        Self.click(rt, btnR[0] + btnR[2] * 0.5, btnR[1] + btnR[3] * 0.5, at: &t)
        #expect(rt.state.clicks == 1, "button inside widget received click")
        #expect(rt.state.edit.cursor == caretOnL0, "clicking widget button must not move caret")

        // 4. Clicking non-interactive background inside the widget gap also does not move caret.
        Self.click(rt, widgetR[0] + widgetR[2] - 12, widgetR[1] + widgetR[3] * 0.5, at: &t)
        #expect(rt.state.clicks == 1)
        #expect(rt.state.edit.cursor == caretOnL0, "clicking widget background must not move caret")

        // 5. Clicking line 1 (below the 90pt gap) hits the exact character range on line 1.
        Self.click(rt, l1[0] + 24, l1[1] + l1[3] * 0.5, at: &t)
        let caretOnL1 = rt.state.edit.cursor
        #expect(caretOnL1 > line1Start && caretOnL1 < line2Start - 1,
                "click on shifted line 1 must hit inside 'second line', got \(caretOnL1)")

        // 6. Clicking line 2 hits inside 'third line'.
        Self.click(rt, l2[0] + 20, l2[1] + l2[3] * 0.5, at: &t)
        let caretOnL2 = rt.state.edit.cursor
        #expect(caretOnL2 > line2Start && caretOnL2 < doc.utf8.count, "click on shifted line 2 must hit inside 'third line', got \(caretOnL2)")
    }

    @Test("lineWidget Up/Down arrow navigation crosses the gap cleanly")
    func lineWidgetUpDownArrowNavigationCrossesGapCleanly() throws {
        struct S { var edit: TextEdit }
        let doc = "abcdef\nghijkl\nmnopqr"
        let l1Start = 7
        let l2Start = 14
        var edit = TextEdit(doc)
        edit.setCaret(3) // "abc|def"
        let rt = Runtime(state: S(edit: edit), viewport: Vec2(320, 320), pixelScale: 1, systemDark: true) { _, _ in
            let field = textInput(key: "field", \S.edit).font(Self.bodyStyle()).w(280).p(6).autofocus()
                .lineWidget(at: 0, height: 80, child: el().key("gap0").bg(Self.widgetBg))
                .lineWidget(at: l1Start, height: 60, child: el().key("gap1").bg(Self.btnBg))
            return col().key("root").child(field)
        }
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 1.0 / 60.0)
        var t = 1.0 / 60.0

        // Down across 80pt gap: line 0 -> line 1.
        Self.sendKey(rt, .arrowDown, at: &t)
        #expect(rt.state.edit.cursor > l1Start && rt.state.edit.cursor < l2Start - 1, "Down crossed gap0 onto line 1: focus=\(rt.state.edit.cursor)")
        let onL1 = rt.state.edit.cursor

        // Down across 60pt gap: line 1 -> line 2.
        Self.sendKey(rt, .arrowDown, at: &t)
        #expect(rt.state.edit.cursor > l2Start && rt.state.edit.cursor < doc.utf8.count, "Down crossed gap1 onto line 2: focus=\(rt.state.edit.cursor)")

        // Up across 60pt gap: line 2 -> line 1.
        Self.sendKey(rt, .arrowUp, at: &t)
        #expect(rt.state.edit.cursor == onL1, "Up crossed gap1 back to exact column on line 1")

        // Up across 80pt gap: line 1 -> line 0.
        Self.sendKey(rt, .arrowUp, at: &t)
        #expect(rt.state.edit.cursor == 3, "Up crossed gap0 back to byte 3 on line 0")

        // Shift+Down selects across gap0 without painting selection rects inside the gap.
        Self.sendKey(rt, .arrowDown, mods: Mods(shift: true), at: &t)
        #expect(rt.state.edit.anchor == 3)
        #expect(rt.state.edit.cursor == onL1)
        let boxes = A11yEditHarness.selectionBoxes(rt, "field")
        #expect(boxes.count == 2, "selection across gap spans 2 text lines: \(boxes)")
        if boxes.count == 2 {
            #expect(boxes[0].y + boxes[0].w <= 21, "line 0 selection stops before gap: \(boxes[0])")
            #expect(boxes[1].y >= 99, "line 1 selection starts after 80pt gap: \(boxes[1])")
        }
    }

    @Test("lineWidget wrapped paragraph interior gap and reflow")
    func lineWidgetWrappedParagraphInteriorGapAndReflow() throws {
        struct S {
            var edit: TextEdit
            var width: Float
        }
        var edit = TextEdit("one two three four five six seven eight nine ten eleven twelve")
        edit.setCaret(2)
        let rt = Runtime(state: S(edit: edit, width: 120), viewport: Vec2(360, 320), pixelScale: 1, systemDark: true) { s, _ in
            let field = textInput(key: "field", \S.edit).font(Self.bodyStyle()).w(s.width).autofocus()
                .lineWidget(at: 0, height: 64, child: el().key("mid").bg(Self.widgetBg))
            return col().key("root").child(field)
        }
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 1.0 / 60.0)
        var t = 1.0 / 60.0

        let l0 = try #require(rt.textLine("field", byteOffset: 0))
        let l1Byte = try #require(l0.next, "wrapped paragraph has a second visual line")
        let l1 = try #require(rt.textLine("field", byteOffset: l1Byte))
        let mid = try #require(Self.rect(rt, "mid"))

        // Widget sits directly below visual line 0, and visual line 1 shifts down by 64pt.
        #expect(abs(mid[1] - (l0.rect[1] + l0.rect[3])) < 0.5, "mid below visual line 0: mid=\(mid) l0=\(l0.rect)")
        #expect(abs(mid[2] - 120) < 0.5 && abs(mid[3] - 64) < 0.5, "mid size: \(mid)")
        #expect(abs(l1.rect[1] - (mid[1] + 64)) < 0.5, "visual line 1 below mid: l1=\(l1.rect) mid=\(mid)")

        // Down arrow steps across interior gap from visual line 0 to visual line 1, Up steps back.
        Self.sendKey(rt, .arrowDown, at: &t)
        #expect(rt.state.edit.cursor >= l1Byte, "Down crossed interior gap onto visual line 1: \(rt.state.edit.cursor)")
        Self.sendKey(rt, .arrowUp, at: &t)
        #expect(rt.state.edit.cursor < l1Byte, "Up crossed interior gap back to visual line 0: \(rt.state.edit.cursor)")

        // Mouse click on visual line 1 below the gap hits inside visual line 1.
        Self.click(rt, l1.rect[0] + 16, l1.rect[1] + l1.rect[3] * 0.5, at: &t)
        #expect(rt.state.edit.cursor >= l1Byte, "click on shifted visual line 1 hit >= \(l1Byte), got \(rt.state.edit.cursor)")

        // Widening the field reflows and resizes the widget to the new full width.
        rt.update(at: t) { s, tx in s.width = 240; tx.instant() }
        t += 1.0 / 60.0
        _ = rt.frame(at: t)
        let midWide = try #require(Self.rect(rt, "mid"))
        let l0Wide = try #require(rt.textLine("field", byteOffset: 0))
        #expect(abs(midWide[2] - 240) < 0.5, "reflowed widget widened to 240: \(midWide)")
        #expect(abs(midWide[1] - (l0Wide.rect[1] + l0Wide.rect[3])) < 0.5)
    }

    @Test("lineWidget with IME preedit, concealed source, stacking, scroll and no-op guards")
    func lineWidgetImePreeditConcealedStackingScrollAndNoopGuards() throws {
        // 1. IME preedit shifts widget byte offsets cleanly so a widget on line 1 stays below line 1.
        struct ImeS { var edit: TextEdit }
        var e = TextEdit("hello\nworld")
        e.setCaret(2)
        let rt = Runtime(state: ImeS(edit: e), viewport: Vec2(320, 200), pixelScale: 1, systemDark: true) { s, _ in
            let l1 = s.edit.text.utf8.count - "world".utf8.count
            let field = textInput(key: "field", \ImeS.edit).font(Self.bodyStyle()).w(280).autofocus()
                .lineWidget(at: l1, height: 50, child: el().key("w-ime").bg(Self.widgetBg))
            return col().key("root").child(field)
        }
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 1.0 / 60.0)
        let wBefore = try #require(Self.rect(rt, "w-ime"))
        _ = rt.ime(.preedit(ImePreedit(text: "日本語", cursorUTF8: 9..<9)), at: 0.05)
        _ = rt.frame(at: 0.066)
        let l1During = try #require(rt.textLine("field", byteOffset: 6)).rect
        let wDuring = try #require(Self.rect(rt, "w-ime"))
        #expect(abs(wDuring[1] - (l1During[1] + l1During[3])) < 0.5, "widget stayed below line 1 during IME preedit: w=\(wDuring) l1=\(l1During)")
        #expect(abs(wDuring[1] - wBefore[1]) < 0.5)

        // 2. Concealed range + lineWidget (Obsidian Live Preview image syntax hidden).
        var ce = TextEdit("![alt](pic.png)\nBody line")
        ce.setConcealed([0..<15])
        let rtC = Runtime(state: ce, viewport: Vec2(300, 200), pixelScale: 1, systemDark: true) { _, _ in
            let field = textInput(key: "field", \TextEdit.self).font(Self.bodyStyle()).w(260)
                .lineWidget(at: 0, height: 72, child: el().key("img-preview").bg(Self.widgetBg))
            return col().key("root").child(field)
        }
        _ = rtC.frame(at: 0)
        let imgR = try #require(Self.rect(rtC, "img-preview"))
        let bodyL = try #require(rtC.textLine("field", byteOffset: 16)).rect
        #expect(abs(imgR[3] - 72) < 0.5)
        #expect(abs(bodyL[1] - (imgR[1] + 72)) < 0.5, "Body line shifted below concealed-source image widget")

        // 3. Multiple widgets on same line stack in order + trailing empty line + scroll lockstep.
        let rtS = Runtime(state: TextEdit("top\n"), viewport: Vec2(260, 120), pixelScale: 1, systemDark: true) { _, _ in
            let field = textInput(key: "field", \TextEdit.self).font(Self.bodyStyle()).w(240)
                .lineWidget(at: 0, height: 30, child: el().key("s0").bg(Self.widgetBg))
                .lineWidget(at: 0, height: 45, child: el().key("s1").bg(Self.btnBg))
                .lineWidget(at: 4, height: 40, child: el().key("tail").bg(Self.widgetBg))
            return col().key("scroller").w(240).h(80).scroll(stickBottom: false).child(field)
        }
        _ = rtS.frame(at: 0)
        let s0 = try #require(Self.rect(rtS, "s0"))
        let s1 = try #require(Self.rect(rtS, "s1"))
        let tail = try #require(Self.rect(rtS, "tail"))
        #expect(abs(s1[1] - (s0[1] + 30)) < 0.5, "second widget on same line stacks below first: s0=\(s0) s1=\(s1)")
        #expect(tail[1] > s1[1] + 45, "trailing empty line widget mounts below trailing line: tail=\(tail)")
        rtS.wheelXY(100, 40, dx: 0, dy: -30, at: 0.05)
        _ = rtS.frame(at: 0.066)
        _ = rtS.frame(at: 0.5)
        let s0After = try #require(Self.rect(rtS, "s0"))
        #expect(s0After[1] < s0[1] - 5, "widget scrolls with field: \(s0[1]) -> \(s0After[1])")

        // 4. No-op guards & builder-order safety.
        struct G { var e = TextEdit("café") }
        let plainEl: El<G> = el()
        let label: El<G> = text("hi")
        #expect(plainEl.lineWidget(at: 0, height: 40, child: el()).children.isEmpty)
        #expect(label.lineWidget(at: 0, height: 40, child: el()).children.isEmpty)
        let input: El<G> = textInput(key: "f", \G.e).font(Self.bodyStyle())
        #expect(input.lineWidget(at: 0, height: 0, child: el()).children.isEmpty)
        #expect(input.lineWidget(at: 0, height: -10, child: el()).children.isEmpty)
        #expect(input.lineWidget(at: 0, height: .nan, child: el()).children.isEmpty)
        #expect(input.singleLine().lineWidget(at: 0, height: 40, child: el()).children.isEmpty)
        #expect(input.lineWidget(at: 0, height: 40, child: el()).singleLine().children.isEmpty)
        #expect(input.secure().lineWidget(at: 0, height: 40, child: el()).children.isEmpty)
        #expect(input.lineWidget(at: 0, height: 40, child: el()).secure().children.isEmpty)

        // Inside 'é' (byte 4) and past the end (99): the El holds no text, so Swift checks these
        // against the bound edit at layout and leaves the widget unplaced (upstream: no child).
        let rtG = Runtime(state: G(), viewport: Vec2(300, 200), pixelScale: 1, systemDark: true) { _, _ in
            col().child(textInput(key: "f", \G.e).font(Self.bodyStyle()).w(200)
                .lineWidget(at: 4, height: 40, child: el().key("mid-scalar").bg(Self.widgetBg))
                .lineWidget(at: 99, height: 40, child: el().key("past-end").bg(Self.widgetBg)))
        }
        _ = rtG.frame(at: 0)
        for key in ["mid-scalar", "past-end"] {
            let r = Self.rect(rtG, key)
            #expect(r == nil || (r![2] == 0 && r![3] == 0), "\(key) must not be placed: \(String(describing: r))")
        }
        let plainG = Runtime(state: G(), viewport: Vec2(300, 200), pixelScale: 1, systemDark: true) { _, _ in
            col().child(textInput(key: "f", \G.e).font(Self.bodyStyle()).w(200))
        }
        _ = plainG.frame(at: 0)
        #expect(Self.rect(rtG, "f")?[3] == Self.rect(plainG, "f")?[3], "invalid anchors reserve no gap")
    }
}
