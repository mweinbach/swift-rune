import Testing
@testable import Rune
@testable import RuneKit

@Suite
struct NumberFieldWiringTests {
    private struct Model {
        var field = NumberFieldState()
        var external: Double? = 10
        var exact: String? = "9007199254740993"
        var acceptCommit = false
        var changes: [Double?] = []
        var commits: [Double?] = []
        var changedText: [String?] = []
        var committedText: [String?] = []
        var phases: [ScrubPhase] = []
        var scrubbed: [String?] = []
        var focus: [Bool] = []
    }

    private func send(_ rt: Runtime<Model>, _ key: Key, at t: Double, shift: Bool = false) {
        let event = KeyEvent(key: key, mods: Mods(shift: shift))
        _ = rt.keyDown(event, at: t)
        _ = rt.keyUp(event, at: t + 0.001)
        _ = rt.frame(at: t + 0.002)
    }

    private func center(_ rt: Runtime<Model>, key: String) throws -> Vec2 {
        let r = try #require(rt.elements().first { !$0.exiting && $0.key == key }).rect
        return Vec2(r[0] + r[2] * 0.5, r[1] + r[3] * 0.5)
    }

    private func click(_ rt: Runtime<Model>, _ key: String, at time: Double) throws {
        let point = try center(rt, key: key)
        rt.pointerMove(to: point, at: time)
        rt.pointerDown(at: point, at: time)
        rt.pointerUp(at: point, at: time + 0.01)
        _ = rt.frame(at: time + 0.02)
    }

    private func nodes(_ node: AccessibilityNode) -> [AccessibilityNode] {
        [node] + node.children.flatMap(nodes)
    }

    @Test
    func exactControlledTextPreservesOnlyMatchingEditorStorage() {
        let spec = NumberField<Model>(.empty()).spec()
        var field = NumberFieldState()
        field.setValueFormatted(nil, text: "é")
        field.edit.setCaret(0)
        ControlledNumber.text("é").synchronize(&field, spec: spec, codec: nil)
        #expect(field.edit.cursor == 0)
        ControlledNumber.text("e\u{301}").synchronize(&field, spec: spec, codec: nil)
        #expect(field.committedText?.utf8.count == 3)
        #expect(field.edit.cursor == 3)
        #expect(field.edit.text.utf8.count == 3)
        ControlledNumber.text("").synchronize(&field, spec: spec, codec: nil)
        #expect(field.committedText == nil && field.value == nil && field.text.isEmpty)
        ControlledNumber.value(-0.0).synchronize(&field, spec: spec, codec: nil)
        #expect(field.value?.bitPattern == Double(0).bitPattern)
        field.edit.setCaret(0)
        ControlledNumber.value(0).synchronize(&field, spec: spec, codec: nil)
        #expect(field.edit.cursor == 0)
        ControlledNumber.value(.infinity).synchronize(&field, spec: spec, codec: nil)
        #expect(field.isEmpty && field.edit.text.isEmpty)
    }

    @Test
    func decimalSeparatorAndUneditedCommitKeepPreciseModel() {
        let spec = NumberField<Model>(.empty()).decimals(2).fixedDecimals(true)
            .decimalSeparator(",").alternateDecimalSeparator("٫").spec()
        var field = NumberFieldState()
        field.setValueFormatted(1.23456, text: "1,23")
        let same = spec.commit(&field, force: true)
        #expect(same.changed == nil)
        #expect(same.committed == .some(1.23456))
        #expect(field.value == 1.23456)
        field.edit.replaceText("invalid")
        #expect(spec.applyInputChange(&field) == nil)
        #expect(field.isInvalid)
        #expect(spec.commit(&field, force: false).committed == .some(1.23456))
        #expect(field.text == "1,23")
        field.edit.replaceText("2٫5")
        #expect(spec.applyInputChange(&field) == .some(2.5))
        #expect(field.committedText == "2,50")
        #expect(field.text == "2٫5")
        #expect(spec.commit(&field, force: false).changed == nil)
        #expect(field.text == "2,50")
        field.edit.replaceText("2.75")
        #expect(spec.applyInputChange(&field) == .some(2.75))
        #expect(field.committedText == "2,75")
        #expect(spec.decimalSeparator("3").decimalSeparator == ".")
    }

    @Test
    func controlledValueTracksExternalUpdatesOnlyWhileIdle() {
        let rt = Runtime(state: Model(), viewport: Vec2(320, 120)) { s, _ in
            col()
                .child(Headless.NumberField<Model>(s.field)
                    .label("Width").range(0...100).decimals(2).controlledValue(s.external)
                    .selectAllOnFocus().onEdit(\.field)
                    .onCommit { s, value in
                        s.commits.append(value)
                        if s.acceptCommit { s.external = value }
                    }
                    .onFocusChangeHandler(.new { (s: inout Model, focused, _) in s.focus.append(focused) })
                    .build().size(180, 30))
                .child(el().key("other").size(80, 28).focusable(true))
        }
        _ = rt.frame(at: 0)
        let wire = NumberField<Model>(rt.state.field).range(0...10).controlledValue(10).wiring()
        #expect(wire.displayEdit.text == "10")
        #expect(wire.incrementDisabled && !wire.decrementDisabled)
        rt.update { s, _ in s.external = 25.5 }
        _ = rt.frame(at: 0.03)
        send(rt, .tab, at: 0.1)
        #expect(rt.state.field.isFocused)
        #expect(rt.state.field.value == 25.5)
        #expect(rt.state.field.edit.selectedText == "25.5")
        send(rt, .text("7"), at: 0.2)
        send(rt, .text("."), at: 0.25)
        #expect(rt.state.field.text == "7.")
        rt.update { s, _ in s.external = 99 }
        _ = rt.frame(at: 0.3)
        #expect(NumberField<Model>(rt.state.field).controlledValue(99).wiring().displayEdit.text == "7.")
        send(rt, .tab, at: 0.4)
        #expect(!rt.state.field.isFocused)
        #expect(rt.state.focus == [true, false])
        #expect(rt.state.commits == [7])
        #expect(NumberField<Model>(rt.state.field).controlledValue(99).wiring().displayEdit.text == "99")
        #expect(NumberField<Model>(rt.state.field).controlledValue(.nan).wiring().displayEdit.text.isEmpty)
        #expect(NumberField<Model>(rt.state.field).controlledValue(-0.0).wiring().displayEdit.text == "0")
        rt.update { s, _ in
            s.external = 1.23456
            s.acceptCommit = true
            s.commits = []
        }
        _ = rt.frame(at: 0.5)
        send(rt, .tab, at: 0.6, shift: true)
        #expect(rt.state.field.text == "1.23")
        #expect(rt.state.field.value == 1.23456)
        send(rt, .enter, at: 0.7)
        #expect(rt.state.commits == [1.23456])
        #expect(rt.state.external == 1.23456)
    }

    @Test
    func codecOverridesApproximateSettingsAndProvidesRange() throws {
        let codec = Int64Codec().range(9_007_199_254_740_992...9_007_199_254_741_002).pageSteps(3)
        let rt = Runtime(state: Model(), viewport: Vec2(340, 130)) { s, _ in
            let input: El<Model> = textInput(key: "exact", \.field.edit).singleLine().size(210, 28)
            return col().child(Headless.NumberField<Model>(s.field)
                .label("Quantity").step(100).range(0...1).integer().codecShared(codec)
                .controlledText(s.exact).selectAllOnFocus().onEditLens(.new(\Model.field))
                .onChangeHandler(.new { (s: inout Model, value, _) in s.changes.append(value) })
                .onChangeTextHandler(.new { (s: inout Model, text, _) in s.changedText.append(text) })
                .onCommitTextHandler(.new { (s: inout Model, text, _) in
                    s.committedText.append(text)
                    s.exact = text
                })
                .input(input)
                .decrementButton(el().key("dec").size(24, 28))
                .incrementButton(el().key("inc").size(24, 28))
                .container(row().key("host").size(300, 30))
                .build())
        }
        _ = rt.frame(at: 0)
        let spin = try #require(nodes(rt.accessibilitySnapshot()).first { $0.id == "exact" })
        #expect(spin.role == .spinbutton)
        #expect(spin.label == "Quantity")
        #expect(spin.range?.min == 9_007_199_254_740_992)
        #expect(spin.range?.step == 1)
        try click(rt, "inc", at: 0.1)
        #expect(rt.state.exact == "9007199254740994")
        #expect(!rt.state.field.isFocused)
        try click(rt, "dec", at: 0.2)
        #expect(rt.state.exact == "9007199254740993")
        rt.update { _, tx in tx.focus("exact") }
        _ = rt.frame(at: 0.3)
        send(rt, .pageUp, at: 0.4)
        #expect(rt.state.exact == "9007199254740996")
        send(rt, .arrowDown, at: 0.5)
        #expect(rt.state.exact == "9007199254740995")
        #expect(rt.state.committedText == rt.state.changedText)
        #expect(rt.state.changes.count == 4)
        #expect(rt.accessibilityAction("exact", .increment, at: 0.6))
        #expect(rt.state.exact == "9007199254740996")
        #expect(rt.accessibilityAction("exact", .setValue, value: .number(12), at: 0.7))
        #expect(rt.state.exact == "9007199254740992")
    }

    @Test
    func customTextOnlyCodecCancelsDraftAndPreservesNilValue() throws {
        struct TokenCodec: NumberFieldCodec {
            func parseDraft(_ text: String) -> CodecDraft {
                if text.isEmpty { return .empty }
                return text == "x" || text == "y" ? .valid(text) : .invalid
            }
            func commit(_ text: String, previous: String?) -> String? {
                switch parseDraft(text) {
                case .valid(let exact): exact
                case .empty: nil
                default: previous
                }
            }
            func step(_ current: String?, steps: Int64) -> String? { steps > 0 ? "y" : "x" }
        }
        let rt = Runtime(state: Model(field: .fromText("x")), viewport: Vec2(280, 120)) { s, cx in
            col().child(NumberField<Model>(key: "token", s.field, \.field)
                .codec(TokenCodec()).range(0...100).selectAllOnFocus().autofocus()
                .caretStyle(CaretStyle(width: 2, inset: 1))
                .onChange { $0.changes.append($1) }
                .onChangeText { $0.changedText.append($1) }
                .onCommitText { $0.committedText.append($1) }
                .build(.neutral(dark: true), cx: cx))
        }
        _ = rt.frame(at: 0)
        let spin = try #require(nodes(rt.accessibilitySnapshot()).first { $0.id == "token-input" })
        #expect(spin.range == nil)
        #expect(rt.state.field.isFocused)
        #expect(rt.state.field.edit.selectedText == "x")
        send(rt, .text("!"), at: 0.1)
        #expect(rt.state.field.text == "!")
        #expect(rt.state.field.isInvalid)
        send(rt, .escape, at: 0.2)
        #expect(rt.state.field.text == "x")
        #expect(!rt.state.field.isInvalid)
        rt.update { _, tx in tx.focus("token-input") }
        _ = rt.frame(at: 0.3)
        send(rt, .arrowUp, at: 0.4)
        #expect(rt.state.changes == [nil])
        #expect(rt.state.changedText == ["y"])
        #expect(rt.state.committedText == ["y"])
        #expect(!rt.state.field.isEmpty)
    }

    @Test
    func controlledScrubUsesMostRecentValueAndTextCallbacksTakePrecedence() throws {
        let rt = Runtime(state: Model(), viewport: Vec2(340, 100)) { s, _ in
            col().child(Headless.NumberField<Model>(s.field, \.field)
                .codec(FixedDecimalCodec(2).fixedDecimals().stepScaled(25))
                .controlledValue(s.external).scrub().scrubRate(4)
                .onChange { $0.changes.append($1) }
                .onCommit { $0.commits.append($1) }
                .onScrubTextHandler(.new { (s: inout Model, text, phase, _) in
                    s.scrubbed.append(text)
                    s.phases.append(phase)
                    if phase == .ended { s.external = text.flatMap(Double.init) }
                })
                .scrubTarget(el().key("grip").size(30, 30))
                .container(row().size(290, 30)).build())
        }
        _ = rt.frame(at: 0)
        rt.update { s, _ in s.external = 12.5 }
        _ = rt.frame(at: 0.05)
        let p = try center(rt, key: "grip")
        rt.pointerMove(to: p, at: 0.1)
        rt.pointerDown(at: p, at: 0.1)
        rt.pointerMove(to: Vec2(p.x + 8, p.y), at: 0.2)
        _ = rt.frame(at: 0.2)
        #expect(rt.state.field.text == "13.00")
        rt.update { s, _ in s.external = 55 }
        _ = rt.frame(at: 0.3)
        rt.pointerMove(to: Vec2(p.x + 12, p.y), at: 0.4)
        rt.pointerUp(at: Vec2(p.x + 12, p.y), at: 0.5)
        _ = rt.frame(at: 0.5)
        #expect(rt.state.phases == [.began, .changed, .changed, .ended])
        #expect(rt.state.scrubbed == ["12.50", "13.00", "13.25", "13.25"])
        #expect(rt.state.external == 13.25)
        #expect(rt.state.changes.isEmpty && rt.state.commits.isEmpty)
        #expect(!rt.state.field.isScrubbing)
    }

    @Test
    func readOnlyAndDisabledSuppressWriters() {
        let snapshot = NumberFieldState(5)
        let source = NumberField<Model>(snapshot, \.field).range(0...10).scrub()
        let readOnly = source.readOnly().wiring()
        #expect(readOnly.isReadOnly && readOnly.decrementDisabled && readOnly.incrementDisabled)
        #expect(!readOnly.scrubActive)
        let editor = source.readOnly().build()
        #expect(editor.a11yReadOnly)
        #expect(editor.handlers.editLens != nil)
        #expect(editor.handlers.onStep == nil)
        #expect(editor.handlers.onSetValue == nil)
        let off = source.invalid().disabled()
        #expect(!off.wiring().isInvalid)
        #expect(!off.build().hasEditAccess)
        #expect(off.build().editAccessWithheld)
        #expect(off.build().handlers.onTextSubmit == nil)
        #expect(off.wiring().bindIncrement(el()).handlers.onPress == nil)
        #expect(source.wiring().scrubActive)
    }

    @Test
    func oneLensAndTextHandlerCanBindTwoStateTypes() {
        struct Other { var nf = NumberFieldState(2); var seen: String? }
        let lens = NumberFieldLens.fromErased(get: { state in
            if let field = state.cast(Model.self, { $0.field }) { return field }
            return state.downcast(Other.self) { $0.nf }
        }, set: { state, field in
            if state.cast(Model.self, { $0.field = field }) == nil {
                state.downcast(Other.self) { $0.nf = field }
            }
        })
        let record = NumberFieldTextHandler.fromErased { state, text, _ in
            if state.cast(Model.self, { $0.changedText.append(text) }) == nil {
                state.downcast(Other.self) { $0.seen = text }
            }
        }
        let one = NumberField<Model>(.empty()).onEditLens(lens).onChangeTextHandler(record).build()
        let two = NumberField<Other>(.empty()).onEditLens(lens).onChangeTextHandler(record).build()
        var model = Model()
        var other = Other()
        var tx = Tx.at(0)
        one.handlers.onStep?(&model, 1, &tx)
        two.handlers.onStep?(&other, -1, &tx)
        #expect(model.changedText == ["1"])
        #expect(other.seen == "1")
        #expect(lens.ptrEq(lens))
        #expect(!lens.ptrEq(.new(\Model.field)))
        var unrelated = 7
        StateAccess.two(&unrelated, &other) { access in
            lens.toEditLens().call(&access) { $0.replaceText("new draft") }
            #expect(lens.call(&access).text == "new draft")
        }
        #expect(other.nf.text == "new draft")
        #expect(unrelated == 7)
    }
}
