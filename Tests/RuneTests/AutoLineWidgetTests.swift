import Testing
@testable import Rune

// The four auto-height scenarios in runtime/tests/line_widget.rs (#6629).
@Suite("Measured line widgets")
struct AutoLineWidgetTests {
    private struct State {
        var edit = TextEdit("Header line\n| A | B |\nAfter table")
        var inner = TextEdit("Inner line 0\nInner line 1")
        var rows = 3
        var width: Float = 320
        var fixedAbove = false
        var clicks = 0
    }

    private typealias Fixture = Sync3355RuntimeA11yEditLineWidgetTests

    private static func table(_ rows: Int) -> El<State> {
        func cell(_ value: String) -> El<State> {
            text(value).font(Fixture.bodyStyle()).wrap(.wrap).grow(1).shrink().minW(0)
        }
        var result: El<State> = col().key("table").p(8).gap(4)
        for i in 0..<rows {
            let a = cell("Row \(i) alpha beta gamma delta")
            let b = cell("Column B description for item \(i) with extra wrapping words")
            result = result.child(row().wFull().gap(8).child(a).child(b))
        }
        return result
    }

    private func box(_ rt: Runtime<State>, _ key: String) throws -> [Float] {
        try #require(rt.element(byKey: key)?.rect)
    }

    @Test(arguments: [Float(1), 2])
    func wrappedTableFollowsFieldAndViewport(scale: Float) throws {
        func make(_ fieldWidth: Bool, withTable: Bool) -> Runtime<State> {
            Runtime(state: State(), viewport: Vec2(420, 1500), pixelScale: scale) { state, _ in
                var field = textInput(key: "field", \State.edit).font(Fixture.bodyStyle()).p(10)
                field = fieldWidth ? field.w(state.width) : field.wFull()
                if withTable { field = field.lineWidgetAuto(at: 12, child: Self.table(state.rows)) }
                return col().wFull().p(12).child(field)
            }
        }
        let plain = make(true, withTable: false)
        _ = plain.frame(at: 0)
        let originalField = try box(plain, "field")
        let originalLine = try #require(plain.textLine("field", byteOffset: 12)).rect
        let originalNext = try #require(plain.textLine("field", byteOffset: 22)).rect

        for fieldWidth in [true, false] {
            let rt = make(fieldWidth, withTable: true)
            var heights: [Float] = []
            for (frame, width) in [Float(320), 160, 320].enumerated() {
                let now = Double(frame) / 60
                if fieldWidth {
                    rt.update(at: now) { s, tx in s.width = width; tx.instant() }
                } else {
                    rt.setViewport(Vec2(width + 24, 1500))
                }
                _ = rt.frame(at: now)
                let field = try box(rt, "field")
                let table = try box(rt, "table")
                let line = try #require(rt.textLine("field", byteOffset: 12)).rect
                let next = try #require(rt.textLine("field", byteOffset: 22)).rect
                #expect(abs(field[2] - width) < 0.5)
                #expect(abs(table[0] - field[0] - 10) < 0.5)
                #expect(abs(table[2] - width + 20) < 0.5)
                #expect(abs(line[1] - originalLine[1]) < 0.5)
                #expect(abs(table[1] - line[1] - line[3]) < 0.5)
                #expect(abs(next[1] - table[1] - table[3]) < 0.5)
                #expect(abs(next[1] - originalNext[1] - table[3]) < 0.5)
                #expect(abs(field[3] - originalField[3] - table[3]) < 0.5)
                #expect(rt.state.edit.text == plain.state.edit.text)
                #expect(rt.state.edit.historyLen() == (0, 0))
                heights.append(table[3])
            }
            #expect(heights[0] > 60)
            #expect(heights[1] > heights[0] + 20)
            #expect(abs(heights[2] - heights[0]) < 0.5)
        }
    }

    @Test(arguments: [false, true])
    func widgetPressRespectsTheKeyboardOwner(touch: Bool) throws {
        enum Action: CaseIterable { case plain, focusable, pressFocus, keyboard }
        for action in Action.allCases {
            let rt = Runtime(state: State(), viewport: Vec2(260, 280), pixelScale: 1) { _, _ in
                var button: El<State> = el().key("action").h(28).bg(Fixture.btnBg)
                    .onClick { $0.clicks += 1 }
                switch action {
                case .plain: break
                case .focusable: button = button.focusable()
                case .pressFocus: button = button.focusOnPress()
                case .keyboard: button = button.onKey { _, _, _ in false }
                }
                return col().child(textInput(key: "field", \State.edit)
                    .font(Fixture.bodyStyle()).w(220).autofocus()
                    .lineWidgetAuto(at: 0, child: button))
            }
            _ = rt.frame(at: 0)
            #expect(rt.focusedKey == "field")
            let rect = try box(rt, "action")
            let p = Vec2(rect[0] + rect[2] / 2, rect[1] + rect[3] / 2)
            if touch {
                rt.touchDown(id: 1, at: p, time: 0.1)
                rt.touchUp(id: 1, at: p, time: 0.15)
                _ = rt.frame(at: 0.2)
            } else {
                var now = 0.0
                Fixture.click(rt, p.x, p.y, at: &now)
            }
            #expect(rt.state.clicks == 1, "action \(action)")
            #expect(rt.focusedKey == (action == .plain ? "field" : "action"), "action \(action)")
        }
    }

    @Test func inputSelectionClickScrollAndChangingContent() throws {
        var state = State(edit: TextEdit("first line\nsecond line\nthird line"), rows: 2)
        state.edit.setCaret(3)
        let rt = Runtime(state: state, viewport: Vec2(280, 260), pixelScale: 1) { s, _ in
            var body: El<State> = col().key("auto")
            if s.rows > 0 {
                let run: El<State> = el().key("run").w(72).h(26).bg(Fixture.btnBg)
                    .onClick { $0.clicks += 1 }.child(text("Run"))
                body = body.p(6).gap(4).child(run)
                for i in 0..<s.rows {
                    body = body.child(text("Dynamic auto-measured row \(i) with wrapping copy")
                        .font(Fixture.bodyStyle()).wrap(.wrap))
                }
            }
            var field = textInput(key: "field", \State.edit).font(Fixture.bodyStyle()).w(240).p(6).autofocus()
            if s.fixedAbove {
                field = field.lineWidgetWithHeight(at: 0, height: .fixed(30), child: el().key("fixed"))
            }
            field = field.lineWidgetWithHeight(at: 0, height: .auto, child: body)
            return col().key("scroller").w(240).h(220).scroll(stickBottom: false).child(field)
        }
        _ = rt.frame(at: 0)
        var now = 1.0 / 60
        _ = rt.frame(at: now)
        func checkStack(_ fixed: Float) throws -> [Float] {
            let first = try #require(rt.textLine("field", byteOffset: 0)).rect
            let second = try #require(rt.textLine("field", byteOffset: 11)).rect
            let block = try box(rt, "auto")
            #expect(abs(block[1] - first[1] - first[3] - fixed) < 0.5)
            #expect(abs(second[1] - block[1] - block[3]) < 0.5)
            return block
        }
        let initial = try checkStack(0)
        #expect(initial[3] > 50)
        let button = try box(rt, "run")
        Fixture.click(rt, button[0] + button[2] / 2, button[1] + button[3] / 2, at: &now)
        #expect(rt.state.clicks == 1)
        #expect(rt.focusedKey == "field")
        #expect(rt.state.edit.cursor == 3)
        Fixture.sendKey(rt, .arrowDown, at: &now)
        let cursor = rt.state.edit.cursor
        #expect(cursor > 11 && cursor < 22)
        Fixture.sendKey(rt, .arrowUp, at: &now)
        #expect(rt.state.edit.cursor == 3)
        Fixture.sendKey(rt, .arrowDown, mods: Mods(shift: true), at: &now)
        #expect(rt.state.edit.anchor == 3)
        #expect(rt.state.edit.cursor == cursor)
        let selection = A11yEditHarness.selectionBoxes(rt, "field")
        try #require(selection.count == 2)
        #expect(selection[1].y - selection[0].y - selection[0].w >= initial[3] - 1)

        let l1 = try #require(rt.textLine("field", byteOffset: 11)).rect
        Fixture.click(rt, l1[0] + 16, l1[1] + l1[3] / 2, at: &now)
        #expect((11..<23).contains(rt.state.edit.cursor))
        func change(rows: Int, fixed: Bool = false) {
            now += 0.1
            rt.update(at: now) { s, tx in
                s.rows = rows
                s.fixedAbove = fixed
                s.edit.setCaret(0)
                tx.instant()
            }
            _ = rt.frame(at: now)
        }
        change(rows: 6)
        let tall = try checkStack(0)
        #expect(tall[3] > initial[3] + 60)
        rt.wheelXY(100, 40, dx: 0, dy: -30, at: now + 0.05)
        _ = rt.frame(at: now + 0.066)
        now += 0.5
        _ = rt.frame(at: now)
        let scrolled = try box(rt, "auto")
        #expect(scrolled[1] < tall[1] - 5)
        change(rows: 0)
        let empty = try checkStack(0)
        #expect(empty[3] == 0)
        change(rows: 1, fixed: true)
        let fixed = try box(rt, "fixed")
        let stacked = try checkStack(30)
        #expect(fixed[3] == 30)
        #expect(abs(stacked[1] - fixed[1] - fixed[3]) < 0.5)
    }

    @Test func liveWidthReconcilesWithoutBuild() throws {
        let width = Live<Float>(320)
        var calls = 0
        let rt = Runtime(state: State(edit: TextEdit("Top\nBottom")), viewport: Vec2(400, 1500)) { s, _ in
            calls += 1
            let field = textInput(key: "field", \State.edit).font(Fixture.bodyStyle()).wFull().p(8)
                .lineWidgetAuto(at: 0, child: Self.table(s.rows))
            return col().w(320).liveWidth(width).child(field)
        }
        rt.checkLiveOnly(false)
        _ = rt.frame(at: 0)
        let wide = try box(rt, "table")
        let initial = calls
        width.set(160)
        _ = rt.frame(at: 1.0 / 60)
        let narrow = try box(rt, "table")
        let line = try #require(rt.textLine("field", byteOffset: 4)).rect
        #expect(calls == initial)
        #expect(narrow[3] > wide[3] + 20)
        #expect(abs(line[1] - narrow[1] - narrow[3]) < 0.5)
    }

    @Test(arguments: [false, true])
    func nestedDetachedFields(automatic: Bool) throws {
        let rt = Runtime(state: State(), viewport: Vec2(420, 1500)) { s, _ in
            let inner = textInput(key: "inner", \State.inner).font(Fixture.bodyStyle()).wFull().p(6)
                .lineWidgetAuto(at: 0, child: Self.table(2))
            let block = col().key("outer").p(8).gap(6).child(inner)
                .child(el().key("tail").wFull().h(20))
            let outer = textInput(key: "field", \State.edit).font(Fixture.bodyStyle()).w(s.width).p(8)
                .lineWidgetWithHeight(at: 0, height: automatic ? .auto : .fixed(480), child: block)
            return col().p(10).child(outer)
        }
        var heights: [Float] = []
        for (t, width) in [Float(340), 210].enumerated() {
            rt.update { s, tx in s.width = width; tx.instant() }
            _ = rt.frame(at: Double(t) / 60)
            let outer = try box(rt, "outer")
            let table = try box(rt, "table")
            let inner = try box(rt, "inner")
            let sibling = try box(rt, "tail")
            let next = try #require(rt.textLine("inner", byteOffset: 13)).rect
            #expect(abs(next[1] - table[1] - table[3]) < 0.5)
            #expect(abs(sibling[1] - inner[1] - inner[3] - 6) < 0.5)
            if automatic {
                #expect(abs(outer[3] - inner[3] - 42) < 0.5)
            } else {
                #expect(outer[3] == 480)
            }
            heights.append(table[3])
        }
        #expect(heights[0] > 40)
        #expect(heights[1] > heights[0] + 20)
    }

    @Test func detachedPreviewFreezesVisibleBytesAndMeasuresWidgets() throws {
        var state = State(edit: TextEdit("secret Hello\nNext").withConcealed([0..<7]))
        let input = textInput(key: "field", \State.edit).font(Fixture.bodyStyle()).w(140)
        let block: El<State> = col().key("table").child(el().h(23)).child(el().h(14))
        let preview = input.lineWidgetAuto(at: 7, child: block)
        let ghost: El<Void> = preview.liftHandlers(
            isValid: { false }, get: { state }, set: { _ in Issue.record("wrote original state") },
            visualOnly: true
        )
        state.edit = TextEdit("different")
        #expect(ghost.isInert && !ghost.focusable && !ghost.isHit)
        #expect(ghost.plainText == "Hello\nNext")
        #expect(ghost.lineWidgetRuns.first?.at == 0)
        let window = Runtime(state: (), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in el() }
        let scene = DragPreviewScene(PreparedDragPreview(ghost, opacity: 1, grab: .zero), window: window)
        let field = try #require(scene.runtime.flatNodes.first { $0.el.keyId == "field" })
        let widget = try #require(scene.runtime.flatNodes.first { $0.el.keyId == "table" })
        #expect(abs(widget.targetRect.height - 37) < 0.01)
        #expect(field.el.lineWidgetRuns.first?.height == 37)
        #expect(widget.targetRect.top > field.targetRect.top)
        #expect(widget.targetRect.bottom < field.targetRect.bottom)
        #expect(window.flatNodes.isEmpty)
    }

    @Test(arguments: [false, true], [false, true])
    func editingPastAnAnchorHidesAndRestoresTheWholeSubtree(automatic: Bool, native: Bool) throws {
        let rt = Runtime(state: State(edit: TextEdit("Alpha\nBeta")), viewport: Vec2(300, 200)) { _, _ in
            let tool: El<State> = el().key("tool").size(88, 26).role(.button).label("Open")
                .onClick { $0.clicks += 1 }
            let block: El<State> = col().key("block").p(4).child(tool)
            let input = textInput(key: "field", \State.edit).font(Fixture.bodyStyle()).w(220)
                .lineWidgetWithHeight(at: 6, height: automatic ? .auto : .fixed(34), child: block)
            return col().sizeFull().child(input)
        }
        func frame(_ time: Double) {
            if native { _ = rt.renderFrame(at: time) } else { _ = rt.frame(at: time) }
        }
        frame(0)
        let tool = try #require(rt.find("tool"))
        #expect(rt.hitTest(at: tool)?.node.key == "tool")
        #expect(A11yEditHarness.a11yNode(rt.accessibilitySnapshot(), id: "tool") != nil)
        rt.update { state, tx in state.edit = TextEdit("A"); tx.instant() }
        frame(0.1)
        let hidden = try #require(rt.flatNodes.first { $0.key == "tool" })
        #expect(hidden.isHidden && hidden.effectiveInert)
        #expect(hidden.targetRect == .zero)
        #expect(rt.hitTest(at: tool)?.node.key != "tool")
        #expect(A11yEditHarness.a11yNode(rt.accessibilitySnapshot(), id: "tool") == nil)
        rt.update { state, tx in state.edit = TextEdit("Alpha\nBeta"); tx.instant() }
        frame(0.2)
        #expect(rt.hitTest(at: tool)?.node.key == "tool")
        #expect(A11yEditHarness.a11yNode(rt.accessibilitySnapshot(), id: "tool") != nil)
        rt.pointerDown(at: tool, at: 0.3)
        rt.pointerUp(at: tool, at: 0.31)
        frame(0.32)
        #expect(rt.state.clicks == 1)
    }

    @Test func automaticAndFixedGapsUseDistinctRoundingAndCacheKeys() {
        let text = TextSystem().shape(text: "Top\nBottom", style: TextStyle(), maxWidth: nil, pixelScale: 2)
        let fixed = LineWidgetRun(at: 0, height: 12.25, child: 0)
        let automatic = LineWidgetRun(at: 0, height: 12.25, child: 0, auto: true)
        let empty = LineWidgetRun(at: 0, height: .nan, child: 1, auto: true)
        let a = text.withLineWidgetGaps([fixed], scale: 2)
        let b = text.withLineWidgetGaps([automatic, empty], scale: 2)
        #expect(a.placed.map(\.height) == [25])
        #expect(b.placed.map(\.height) == [24.5, 0])
        #expect(abs(a.shaped.lineTopPt(1) - b.shaped.lineTopPt(1) - 0.25) < 0.001)
        #expect(LineWidgetLayout.mixShapeKey(7, [fixed]) != LineWidgetLayout.mixShapeKey(7, [automatic]))
    }

    @Test func invalidAnchorsPoliciesAndFractionalHeight() throws {
        let input = textInput(key: "field", \State.edit)
        let label: El<State> = text("label")
        #expect(label.lineWidgetAuto(at: 0, child: el()).children.isEmpty)
        #expect(input.singleLine().lineWidgetAuto(at: 0, child: el()).children.isEmpty)
        #expect(input.lineWidgetAuto(at: 0, child: el()).singleLine().children.isEmpty)
        #expect(input.secure().lineWidgetAuto(at: 0, child: el()).children.isEmpty)
        #expect(input.lineWidgetAuto(at: 0, child: el()).secure().children.isEmpty)
        for invalid in [Float(0), -1, .nan, .infinity] {
            let bad = input.lineWidgetWithHeight(at: 0, height: .fixed(invalid), child: el())
            #expect(bad.children.isEmpty)
        }
        let rt = Runtime(state: State(edit: TextEdit("café\nmore")), viewport: Vec2(300, 200)) { _, _ in
            col().child(input.font(Fixture.bodyStyle()).w(200)
                .lineWidgetAuto(at: 4, child: el().key("mid").h(42))
                .lineWidgetAuto(at: 99, child: el().key("past").h(42))
                .lineWidgetAuto(at: 0, child: el().key("fraction").h(12.25)))
        }
        _ = rt.frame(at: 0)
        for invalid in ["mid", "past"] {
            #expect((rt.element(byKey: invalid)?.rect[3] ?? 0) == 0)
        }
        let fraction = try box(rt, "fraction")
        let next = try #require(rt.textLine("field", byteOffset: 6)).rect
        #expect(abs(fraction[3] - 12.25) < 0.01)
        #expect(abs(next[1] - fraction[1] - fraction[3]) < 0.01)
    }
}
