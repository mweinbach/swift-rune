import Foundation
import Testing
@testable import RuneKit
@testable import Rune
@testable import RuneMotion

@MainActor
@Suite("Sync 3086 Kit Parity Tests (upstream 45e237552..1f3a96306)")
struct Sync3086KitTests {

    // MARK: - Helpers

    private func findElement<S>(_ rt: Runtime<S>, key: String) -> ElementInfo? {
        rt.elements().first { !$0.exiting && $0.key == key }
    }

    private func findRect<S>(_ rt: Runtime<S>, key: String) -> [Float]? {
        findElement(rt, key: key)?.rect
    }

    private func focusedKey<S>(_ rt: Runtime<S>) -> String? {
        rt.elements().first { !$0.exiting && $0.focused }?.key
    }

    private func findA11yNode(_ node: AccessibilityNode, key: String) -> AccessibilityNode? {
        if node.id == key { return node }
        for child in node.children {
            if let hit = findA11yNode(child, key: key) { return hit }
        }
        return nil
    }

    private func allA11yNodes(_ node: AccessibilityNode, role: ElementRole) -> [AccessibilityNode] {
        var out: [AccessibilityNode] = []
        func walk(_ n: AccessibilityNode) {
            if n.role == role { out.append(n) }
            for child in n.children { walk(child) }
        }
        walk(node)
        return out
    }

    private func simd4ApproxEqual(_ a: SIMD4<Float>, _ b: SIMD4<Float>, eps: Float = 0.01) -> Bool {
        abs(a.x - b.x) < eps && abs(a.y - b.y) < eps && abs(a.z - b.z) < eps && abs(a.w - b.w) < eps
    }

    private func caretFill<S>(_ rt: Runtime<S>, instances: [RenderInstance], key: String) throws -> SIMD4<Float> {
        let info = try #require(findElement(rt, key: key), "Missing element \(key)")
        let caret = try #require(info.caret, "No caret on \(key)")
        let hit = try #require(instances.first { inst in
            inst.params.y == KIND_RECT
                && inst.rect.z <= 2.5
                && abs(inst.rect.x - caret[0]) <= 1.0
                && inst.rect.y >= caret[1] - 0.5
                && inst.rect.y + inst.rect.w <= caret[1] + caret[3] + 0.5
        }, "No caret rect instance near \(caret) for \(key)")
        return hit.fill
    }

    private func hasSelectionFill<S>(_ rt: Runtime<S>, instances: [RenderInstance], key: String, expected: SIMD4<Float>) throws -> Bool {
        let r = try #require(findRect(rt, key: key), "Missing element \(key)")
        return instances.contains { inst in
            inst.params.y == KIND_RECT
                && inst.rect.z > 3.0
                && inst.rect.x >= r[0] - 0.5
                && inst.rect.x + inst.rect.z <= r[0] + r[2] + 0.5
                && inst.rect.y >= r[1] - 0.5
                && inst.rect.y + inst.rect.w <= r[1] + r[3] + 0.5
                && simd4ApproxEqual(inst.fill, expected)
        }
    }

    // MARK: - 1. Kit Opt-In Defaults & nonblank Dedupe (`ce62b6c8d`, `7906ba6b5`)

    @Test("Kit.neutral defaults segmentsFitLabels and popoverEscape to false and kitNonblank filters blank names")
    func kitOptInDefaultsAndNonblank() {
        for dark in [false, true] {
            let k = Kit.neutral(dark: dark)
            #expect(k.segmentsFitLabels == false)
            #expect(k.popoverEscape == false)
        }
        #expect(kitNonblank("") == nil)
        #expect(kitNonblank("   \t\n ") == nil)
        #expect(kitNonblank("File actions") == "File actions")
    }

    // MARK: - 2. Button.pressed & IconButton.pressed (`d16639a92`, `tests/a11y/controls.rs`)

    @Test("toggle_buttons_read_pressed_never_expanded (tests/a11y/controls.rs)")
    func toggleButtonsReadPressedNeverExpanded() throws {
        struct App {
            var on = false
            var open = false
        }
        let k = Kit.neutral(dark: true)
        let rt = Runtime(state: App(), viewport: Vec2(400, 200), pixelScale: 1.0, systemDark: true) { s, _ in
            col()
                .gap(8.0)
                .child(
                    Button<App>(key: "read", "Read")
                        .variant(.ghostMuted)
                        .pressed(s.on)
                        .onPress { s in s.on.toggle() }
                        .build(k)
                )
                .child(
                    IconButton<App>(key: "highlight", svg: k.glyph.copy)
                        .label("Highlight")
                        .variant(.ghostMuted)
                        .pressed(s.on)
                        .build(k)
                )
                .child(
                    Button<App>(key: "more", "More")
                        .variant(.ghostMuted)
                        .expanded(s.open)
                        .build(k)
                )
        }
        _ = rt.frame(at: 0.0)
        let tree0 = rt.accessibilitySnapshot()
        for key in ["read", "highlight"] {
            let b = try #require(findA11yNode(tree0, key: key))
            #expect(b.role == .button)
            #expect(b.toggled == .falseState, "off reads not pressed: \(key)")
            #expect(b.isExpanded == nil, "a toggle isn't a disclosure: \(key)")
            #expect(!b.actions.contains(.expand) && !b.actions.contains(.collapse))
        }
        let more = try #require(findA11yNode(tree0, key: "more"))
        #expect(more.isExpanded == false, "a menu's trigger still reads its menu")

        // GhostMuted pressed(false) uses transparent fill; clicking toggles pressed(true) -> held pressed fill + checked.
        let readEl = try #require(findElement(rt, key: "read"))
        #expect(rt.accessibilityAction(readEl.path, .press, at: 0.02))
        _ = rt.frame(at: 0.03)
        #expect(rt.state.on == true)

        let tree1 = rt.accessibilitySnapshot()
        for key in ["read", "highlight"] {
            let b = try #require(findA11yNode(tree1, key: key))
            #expect(b.toggled == .trueState, "on reads pressed: \(key)")
            #expect(b.isExpanded == nil, "pressed toggle never reads expanded: \(key)")
        }

        // Verify GhostMuted visual fill holds pressed fill when pressed(true) and not disabled.
        let btnOn: El<App> = Button<App>("Read").variant(.ghostMuted).pressed(true).build(k)
        let btnOff: El<App> = Button<App>("Read").variant(.ghostMuted).pressed(false).build(k)
        #expect(btnOn.background == k.c.pressed)
        #expect(btnOff.background == .transparent)

        let iconOn: El<App> = IconButton<App>(svg: k.glyph.copy).label("H").variant(.ghostMuted).pressed(true).build(k)
        let iconOff: El<App> = IconButton<App>(svg: k.glyph.copy).label("H").variant(.ghostMuted).pressed(false).build(k)
        #expect(iconOn.background == k.c.pressed)
        #expect(iconOff.background == .transparent)
    }

    // MARK: - 3. Text Fields caretColor, selectionColor, selectionStyle, caretBlink (`4e821938f`, `7c3ebc0fd`)

    @Test("kit_fields_caret_and_selection_colors (controls/text_input/tests.rs)")
    func kitFieldsCaretAndSelectionColors() throws {
        let accent = Color(r: 0.9, g: 0.2, b: 0.4, a: 1.0)
        let customSel = Color(r: 0.1, g: 0.7, b: 0.3, a: 0.35)
        let styledSel = Color(r: 0.8, g: 0.5, b: 0.1, a: 0.4)
        let styledInk = Color(r: 0.05, g: 0.05, b: 0.05, a: 1.0)

        struct S {
            var tiDefault = TextEdit("hello")
            var tiCaret = TextEdit("hello")
            var tiBlinkOff = TextEdit("hello")
            var tiBoth = TextEdit("hello")
            var tiStyled = TextEdit("hello")
            var taCaret = TextEdit("hello", multiline: true)
            var tfCaret = TextEdit("hello")
            var nfCaret = NumberFieldState(42.0)
        }

        let rt = Runtime(state: S(), viewport: Vec2(360, 640), pixelScale: 1.0, systemDark: true) { s, cx in
            let k = Kit.neutral(dark: true)
            let selStyle = SelectionStyle(highlight: styledSel).ink(styledInk)
            return col()
                .p(12.0)
                .gap(8.0)
                .child(
                    TextInput<S>(key: "ti-default", \.tiDefault)
                        .label("Default")
                        .build(k, cx: cx)
                )
                .child(
                    TextInput<S>(key: "ti-caret", \.tiCaret)
                        .label("Caret")
                        .caretColor(accent)
                        .build(k, cx: cx)
                )
                .child(
                    TextInput<S>(key: "ti-blink-off", \.tiBlinkOff)
                        .label("Blink off")
                        .caretColor(.transparent)
                        .build(k, cx: cx)
                )
                .child(
                    TextInput<S>(key: "ti-both", \.tiBoth)
                        .label("Both")
                        .selectionColor(customSel)
                        .caretColor(accent)
                        .build(k, cx: cx)
                )
                .child(
                    TextInput<S>(key: "ti-styled", \.tiStyled)
                        .label("Styled")
                        .selectionStyle(selStyle)
                        .build(k, cx: cx)
                )
                .child(
                    TextArea<S>(key: "ta-caret", \.taCaret)
                        .label("Area")
                        .caretColor(accent)
                        .selectionColor(customSel)
                        .rows(1)
                        .build(k, cx: cx)
                )
                .child(
                    TextField<S>(key: "tf-caret", "Name", \.tfCaret)
                        .caretColor(accent)
                        .selectionColor(customSel)
                        .build(k)
                )
                .child(
                    NumberField<S>(key: "nf-caret", s.nfCaret, \.nfCaret)
                        .label("Amount")
                        .caretColor(accent)
                        .selectionColor(customSel)
                        .build(k, cx: cx)
                )
        }
        rt.setSrgbBlend(false)
        var now = 0.0
        _ = rt.renderFrame(at: now)
        let k = Theme.withBlend(false) { Kit.neutral(dark: true) }

        func focusField(_ key: String, select: Bool) -> [RenderInstance] {
            guard let r = findRect(rt, key: key) else {
                Issue.record("Missing \(key)")
                return []
            }
            let pt = Vec2(r[0] + r[2] * 0.5, r[1] + r[3] * 0.5)
            now += 0.01
            rt.pointerDown(at: pt, at: now)
            rt.pointerUp(at: pt, at: now)
            _ = rt.renderFrame(at: now)
            now += 0.01
            rt.update(at: now) { s, tx in
                func apply(_ e: inout TextEdit) {
                    if select {
                        e.selectAll()
                    } else {
                        e.setCursor(utf8Offset: e.text.utf8.count, extendSelection: false)
                    }
                }
                switch key {
                case "ti-default-input": apply(&s.tiDefault)
                case "ti-caret-input": apply(&s.tiCaret)
                case "ti-blink-off-input": apply(&s.tiBlinkOff)
                case "ti-both-input": apply(&s.tiBoth)
                case "ti-styled-input": apply(&s.tiStyled)
                case "ta-caret-input": apply(&s.taCaret)
                case "tf-caret-input": apply(&s.tfCaret)
                case "nf-caret-input": apply(&s.nfCaret.edit)
                default: break
                }
                tx.instant()
            }
            return rt.renderFrame(at: now).instances
        }

        // Default TextInput keeps textBase for caret and Kit.selection() for selection.
        var insts = focusField("ti-default-input", select: false)
        #expect(simd4ApproxEqual(try caretFill(rt, instances: insts, key: "ti-default-input"), k.c.textBase.premul()))
        insts = focusField("ti-default-input", select: true)
        #expect(try hasSelectionFill(rt, instances: insts, key: "ti-default-input", expected: k.selection().premul()))

        // caretColor alone overrides only the caret and preserves Kit.selection().
        insts = focusField("ti-caret-input", select: false)
        #expect(simd4ApproxEqual(try caretFill(rt, instances: insts, key: "ti-caret-input"), accent.premul()))
        insts = focusField("ti-caret-input", select: true)
        #expect(try hasSelectionFill(rt, instances: insts, key: "ti-caret-input", expected: k.selection().premul()))

        // Transparent caretColor paints transparent while keeping caret geometry.
        insts = focusField("ti-blink-off-input", select: false)
        #expect(simd4ApproxEqual(try caretFill(rt, instances: insts, key: "ti-blink-off-input"), Color.transparent.premul()))

        // caretColor + selectionColor work together on TextInput, TextArea, TextField, and NumberField.
        for key in ["ti-both-input", "ta-caret-input", "tf-caret-input", "nf-caret-input"] {
            insts = focusField(key, select: false)
            #expect(simd4ApproxEqual(try caretFill(rt, instances: insts, key: key), accent.premul()), "\(key) caretColor")
            insts = focusField(key, select: true)
            #expect(try hasSelectionFill(rt, instances: insts, key: key, expected: customSel.premul()), "\(key) selectionColor")
        }

        // selectionStyle reaches the inner editor.
        insts = focusField("ti-styled-input", select: true)
        #expect(try hasSelectionFill(rt, instances: insts, key: "ti-styled-input", expected: styledSel.premul()))
    }

    @Test("caret_blink_opt_out_reaches_all_kit_text_fields (controls/text_input/tests.rs)")
    func caretBlinkOptOutReachesAllKitTextFields() {
        struct State {
            var ti = TextEdit("one")
            var ta = TextEdit("two", multiline: true)
            var tf = TextEdit("three")
            var nf = NumberFieldState(42.0)
            var blink = true
        }
        let rt = Runtime(state: State(), viewport: Vec2(360, 260), pixelScale: 1.0, systemDark: true) { s, cx in
            let k = Kit.neutral(dark: true)
            return col()
                .size(360.0, 260.0)
                .child(TextInput<State>(key: "ti", \.ti).label("TI").caretBlink(s.blink).build(k, cx: cx))
                .child(TextArea<State>(key: "ta", \.ta).label("TA").caretBlink(s.blink).rows(1).build(k, cx: cx))
                .child(TextField<State>(key: "tf", "TF", \.tf).caretBlink(s.blink).build(k))
                .child(NumberField<State>(key: "nf", s.nf, \.nf).label("NF").caretBlink(s.blink).build(k, cx: cx))
        }
        rt.setSystemCaretBlink((0.5, 0.5))
        rt.dispatchFocus(true, at: 0.0)
        _ = rt.renderFrame(at: 0.0)
        rt.update(at: 0.01) { _, tx in tx.focus("ti-input", focusVisible: false) }
        _ = rt.renderFrame(at: 0.01)
        #expect(rt.caretBlinkWakeDeadline() != nil, "focused kit TextInput blinks by default")

        // Opting out via .caretBlink(false) stops blink wakes on TextInput, TextArea, TextField, and NumberField.
        rt.update(at: 0.02) { s, _ in s.blink = false }
        var t = 0.5
        for key in ["ti-input", "ta-input", "tf-input", "nf-input"] {
            rt.update(at: t) { _, tx in tx.focus(key, focusVisible: false) }
            _ = rt.renderFrame(at: t)
            #expect(rt.caretBlinkWakeDeadline() == nil, "kit field \(key) with caretBlink(false) must schedule zero wakes")
            t += 0.5
        }
    }

    // MARK: - 4. Dialog Wrapping Title & closeButton(false) (`f5c30c557`, `d4c59b88e`)

    @Test("close_button_false_leaves_out_the_x_and_escape_still_closes (overlays/dialog_tests.rs)")
    func dialogCloseButtonFalseLeavesOutXAndEscapeStillCloses() {
        struct App {
            var open: Bool
            var shown: Bool
        }
        func makeRuntime(open: Bool, shown: Bool) -> Runtime<App> {
            Runtime(state: App(open: open, shown: shown), viewport: Vec2(400, 300), pixelScale: 1.0, systemDark: true) { s, _ in
                let k = Kit.neutral(dark: true)
                var layer: [El<App>] = []
                Dialog<App>("d", "Delete “Notes”?")
                    .open(s.open)
                    .closeButton(s.shown)
                    .onClose { s in s.open = false }
                    .child(col().w(200.0).h(40.0))
                    .build(kit: k, layer: &layer)
                return RuneKit.root(col().wFull().hFull(), layer)
            }
        }

        let rtDefault = makeRuntime(open: true, shown: true)
        _ = rtDefault.frame(at: 0.0)
        #expect(findElement(rtDefault, key: "close") != nil, "the default shows it")

        let rtHidden = makeRuntime(open: true, shown: false)
        _ = rtHidden.frame(at: 0.0)
        #expect(findElement(rtHidden, key: "close") == nil, "closeButton(false) leaves it out")
        _ = rtHidden.keyDown(KeyEvent(key: .escape, mods: .none), at: 0.02)
        _ = rtHidden.frame(at: 1.0)
        #expect(!rtHidden.state.open, "Escape still requests dismissal")
    }

    @Test("dialog_title_wraps_before_the_close_button (tests/integration/dialog_select.rs)")
    func dialogTitleWrapsBeforeTheCloseButton() throws {
        let titleText = "Einige Änderungen konnten nicht wiederhergestellt werden"
        struct Empty {}
        for vw in [Float(600.0), Float(320.0)] {
            let rt = Runtime(state: Empty(), viewport: Vec2(vw, 400), pixelScale: 1.0, systemDark: true) { _, _ in
                let k = Kit.neutral(dark: true)
                var layer: [El<Empty>] = []
                Dialog<Empty>("d", titleText)
                    .width(380.0)
                    .open(true)
                    .fit()
                    .description("Die Datei hat sich geändert.")
                    .onClose { _ in }
                    .build(kit: k, layer: &layer)
                return RuneKit.root(el().wFull().hFull(), layer)
            }
            for i in 0..<60 { _ = rt.frame(at: Double(i) / 60.0) }
            let els = rt.elements().filter { !$0.exiting }
            let panel = try #require(els.first { $0.key == "d-dialog" })
            let close = try #require(els.first { $0.key == "close" })
            let title = try #require(els.first { $0.text == titleText })
            #expect(title.rect[0] >= panel.rect[0] + 16.0 - 0.5, "title starts inside left padding at width \(vw)")
            #expect(title.rect[0] + title.rect[2] <= close.rect[0] + 0.5, "title stops before close button at width \(vw)")
            #expect(title.rect[3] >= 35.0, "title wraps onto a second line at width \(vw): \(title.rect)")
            #expect(panel.rect[3] > 76.0, "fitted card grows for the wrapped title at width \(vw): \(panel.rect)")
        }
    }

    // MARK: - 5. SegmentedControl segmentsFitLabels & labelsFit (`a8e1c27de`, `ce62b6c8d`)

    @Test("SegmentedControl segmentsFitLabels opt-in, labelsFit, indicator follow, out-of-range selection, and equal default (tests/integration/segmented.rs)")
    func segmentedControlSegmentsFitLabels() throws {
        func fittingKit() -> Kit {
            var k = Kit.neutral(dark: true)
            k.segmentsFitLabels = true
            return k
        }
        let labels = ["Без потерь", "Сбалансированное", "Максимум"]
        let fitK = fittingKit()
        let defaultK = Kit.neutral(dark: true)

        #expect(SegmentedControl<Int>(labels: labels, selected: nil).width(392.0).labelsFit(fitK))
        #expect(!SegmentedControl<Int>(labels: labels, selected: nil).width(240.0).labelsFit(fitK), "too narrow for all three")
        #expect(!SegmentedControl<Int>(labels: labels, selected: nil).width(392.0).labelsFit(defaultK), "default stays equal and cuts long label")

        // 1. Opt-in label-sized segments: long label takes room short ones leave and indicator follows.
        let rtFit = Runtime(state: 1, viewport: Vec2(600, 100), pixelScale: 1.0, systemDark: true) { sel, _ in
            row().child(
                SegmentedControl<Int>(labels: labels, selected: sel)
                    .width(392.0)
                    .build(fitK, key: "seg")
            )
        }
        for i in 0..<60 { _ = rtFit.frame(at: Double(i) / 60.0) }
        let elsFit = rtFit.elements().filter { !$0.exiting }
        for l in labels {
            let lbl = try #require(elsFit.first { $0.text == l })
            #expect(!lbl.textCut, "\(l) reads whole: \(lbl.rect)")
        }
        let widthsFit = try (0..<3).map { try #require(findRect(rtFit, key: "seg-segment\($0)"))[2] }
        #expect(widthsFit[1] > widthsFit[0] && widthsFit[1] > widthsFit[2], "long label's segment is widest: \(widthsFit)")
        #expect(abs(widthsFit.reduce(0, +) - 392.0) < 0.05, "they fill the width: \(widthsFit)")
        let indicator = try #require(findRect(rtFit, key: "seg-indicator"))
        let target = try #require(findRect(rtFit, key: "seg-segment1"))
        #expect(abs(indicator[0] - target[0]) < 0.05 && abs(indicator[2] - target[2]) < 0.05)

        // 2. Labels that fit equal shares keep equal segments.
        let rtEqual = Runtime(state: 0, viewport: Vec2(600, 100), pixelScale: 1.0, systemDark: true) { _, _ in
            row().child(
                SegmentedControl<Int>(labels: ["A", "Longer", "C"], selected: 0)
                    .width(300.0)
                    .build(fitK, key: "seg")
            )
        }
        _ = rtEqual.frame(at: 0.0)
        let widthsEq = try (0..<3).map { try #require(findRect(rtEqual, key: "seg-segment\($0)"))[2] }
        #expect(widthsEq.allSatisfy { abs($0 - 100.0) < 0.05 }, "equal: \(widthsEq)")

        // 3. Selection past last label-sized segment builds safely without out-of-bounds crash.
        let rtOob = Runtime(state: 0, viewport: Vec2(600, 100), pixelScale: 1.0, systemDark: true) { _, _ in
            row().child(
                SegmentedControl<Int>(labels: labels, selected: 3)
                    .width(392.0)
                    .build(fitK, key: "seg")
            )
        }
        _ = rtOob.frame(at: 0.0)
        #expect(try #require(findRect(rtOob, key: "seg-segment1"))[2] > #require(findRect(rtOob, key: "seg-segment0"))[2])

        // 4. Default (segmentsFitLabels == false): segments stay equal and long label is cut.
        let rtDefault = Runtime(state: 1, viewport: Vec2(600, 100), pixelScale: 1.0, systemDark: true) { sel, _ in
            row().child(
                SegmentedControl<Int>(labels: labels, selected: sel)
                    .width(392.0)
                    .build(defaultK, key: "seg")
            )
        }
        for i in 0..<60 { _ = rtDefault.frame(at: Double(i) / 60.0) }
        let widthsDef = try (0..<3).map { try #require(findRect(rtDefault, key: "seg-segment\($0)"))[2] }
        #expect(widthsDef.allSatisfy { abs($0 - widthsDef[0]) < 0.05 }, "equal segments by default: \(widthsDef)")
    }

    // MARK: - 6. Popover Escape (opt-in `Kit.popoverEscape`) & Popover Focus (`52377cad8`, `ce62b6c8d`, `f4853698b`)

    @Test("escape_closes_a_popover_wherever_focus_is and by_default_escape_leaves_a_popover_open (tests/integration/popover_escape.rs)")
    func popoverEscapeOptInAndDefault() throws {
        struct State { var open = false }
        func escapingKit() -> Kit {
            var k = Kit.neutral(dark: true)
            k.popoverEscape = true
            return k
        }
        let escK = escapingKit()
        let rt = Runtime(state: State(), viewport: Vec2(400, 400), pixelScale: 1.0, systemDark: true) { s, cx in
            var layer: [El<State>] = []
            let trigger: El<State> = Button<State>(key: "open", "Open").onPress { s in s.open = true }.build(escK)
            let body = Popover<State>("details")
                .trigger(trigger)
                .open(s.open)
                .onClose { s in s.open = false }
                .child(Button<State>(key: "close", "Close").onPress { s in s.open = false }.build(escK))
                .build(kit: escK, layer: &layer, cx: cx)
            return RuneKit.root(body, layer)
        }
        var t = 0.0
        _ = rt.frame(at: t)
        // Opened by a click: focus isn't in it, and Escape still closes it.
        let r = try #require(findRect(rt, key: "open"))
        t += 0.01
        rt.pointerDown(at: Vec2(r[0] + 5.0, r[1] + 5.0), at: t)
        rt.pointerUp(at: Vec2(r[0] + 5.0, r[1] + 5.0), at: t)
        _ = rt.frame(at: t)
        #expect(rt.state.open)
        t += 0.01
        _ = rt.keyDown(KeyEvent(key: .escape, mods: .none), at: t)
        _ = rt.frame(at: t)
        #expect(!rt.state.open, "Escape closes a popover a click opened")

        // Opened from keyboard with focus moved inside: focus returns to trigger after Escape.
        t += 0.01
        rt.update(at: t) { _, tx in tx.focus("open", focusVisible: true) }
        _ = rt.frame(at: t)
        t += 0.01
        _ = rt.keyDown(KeyEvent(key: .space, mods: .none), at: t)
        _ = rt.frame(at: t)
        #expect(rt.state.open)
        t += 0.01
        rt.update(at: t) { _, tx in tx.focus("close", focusVisible: true) }
        _ = rt.frame(at: t)
        #expect(focusedKey(rt) == "close")
        t += 0.01
        _ = rt.keyDown(KeyEvent(key: .escape, mods: .none), at: t)
        _ = rt.frame(at: t)
        #expect(!rt.state.open, "Escape closes a popover with focus inside")
        for _ in 0..<60 { t += 1.0 / 60.0; _ = rt.frame(at: t) }
        #expect(focusedKey(rt) == "open")

        // Default kit (popoverEscape == false): Escape leaves the popover open.
        let defK = Kit.neutral(dark: true)
        let rtDef = Runtime(state: State(open: true), viewport: Vec2(400, 400), pixelScale: 1.0, systemDark: true) { s, cx in
            var layer: [El<State>] = []
            let trigger: El<State> = Button<State>(key: "open", "Open").onPress { s in s.open = true }.build(defK)
            let body = Popover<State>("details")
                .trigger(trigger)
                .open(s.open)
                .onClose { s in s.open = false }
                .child(Button<State>(key: "close", "Close").onPress { s in s.open = false }.build(defK))
                .build(kit: defK, layer: &layer, cx: cx)
            return RuneKit.root(body, layer)
        }
        _ = rtDef.frame(at: 0.0)
        _ = rtDef.keyDown(KeyEvent(key: .escape, mods: .none), at: 0.01)
        _ = rtDef.frame(at: 0.02)
        #expect(rtDef.state.open, "by default Escape leaves a popover open")
    }

    @Test("escape_in_a_popovers_field_and_field_consumed_escape_and_modal_precedence (tests/integration/popover_escape.rs)")
    func popoverEscapeInFieldsAndModals() {
        var escK = Kit.neutral(dark: true)
        escK.popoverEscape = true

        // 1. Escape in a popover's field closes the popover at once and callback sees typed text.
        struct Note {
            var open = true
            var note = TextEdit("")
            var closed: [String] = []
        }
        let rtNote = Runtime(state: Note(), viewport: Vec2(400, 400), pixelScale: 1.0, systemDark: true) { s, cx in
            var layer: [El<Note>] = []
            let field: El<Note> = Rune.textInput(key: "note", \Note.note)
                .font(TextStyle(size: 14.0, weight: 400.0))
                .size(160.0, 24.0)
            let body = Popover<Note>("note-pop")
                .open(s.open)
                .trigger(Button<Note>(key: "note-button", "Note").onPress { s in s.open = true }.build(escK))
                .onClose { s in s.open = false; s.closed.append(s.note.text) }
                .child(field)
                .build(kit: escK, layer: &layer, cx: cx)
            return RuneKit.root(body, layer)
        }
        var t = 0.0
        _ = rtNote.frame(at: t)
        t += 0.01
        rtNote.update(at: t) { _, tx in tx.focus("note", focusVisible: true) }
        _ = rtNote.frame(at: t)
        for ch in ["h", "i"] {
            t += 0.01
            _ = rtNote.keyDown(KeyEvent(key: .text(ch), mods: .none), at: t)
            _ = rtNote.frame(at: t)
        }
        t += 0.01
        _ = rtNote.keyDown(KeyEvent(key: .escape, mods: .none), at: t)
        _ = rtNote.frame(at: t)
        #expect(!rtNote.state.open, "one Escape closes it, not only the field's focus")
        #expect(rtNote.state.closed == ["hi"], "close callback sees the text typed")

        // 2. Escape the focused field consumes itself keeps the popover open; second Escape closes it.
        struct Search {
            var open = true
            var query = TextEdit("")
            var cleared = 0
        }
        let rtSearch = Runtime(state: Search(), viewport: Vec2(400, 400), pixelScale: 1.0, systemDark: true) { s, cx in
            var layer: [El<Search>] = []
            let field: El<Search> = Rune.textInput(key: "query", \Search.query)
                .font(TextStyle(size: 14.0, weight: 400.0))
                .size(160.0, 24.0)
                .onInputKey { s, ev, _ in
                    guard ev.key == .escape, s.cleared == 0 else { return false }
                    s.cleared += 1
                    return true
                }
            let body = Popover<Search>("search-pop")
                .open(s.open)
                .trigger(Button<Search>(key: "search-button", "Search").onPress { s in s.open = true }.build(escK))
                .onClose { s in s.open = false }
                .child(field)
                .build(kit: escK, layer: &layer, cx: cx)
            return RuneKit.root(body, layer)
        }
        t = 0.0
        _ = rtSearch.frame(at: t)
        t += 0.01
        rtSearch.update(at: t) { _, tx in tx.focus("query", focusVisible: true) }
        _ = rtSearch.frame(at: t)
        t += 0.01
        _ = rtSearch.keyDown(KeyEvent(key: .escape, mods: .none), at: t)
        _ = rtSearch.frame(at: t)
        #expect(rtSearch.state.cleared == 1 && rtSearch.state.open, "field took Escape; popover stays")
        t += 0.01
        _ = rtSearch.keyDown(KeyEvent(key: .escape, mods: .none), at: t)
        _ = rtSearch.frame(at: t)
        #expect(!rtSearch.state.open, "next Escape passed on by field closes popover")

        // 3. Escape closes a surface inside an open modal first and leaves one behind it.
        struct Modal {
            var modal = true
            var inside = true
            var behind = true
        }
        let rtModal = Runtime(state: Modal(), viewport: Vec2(400, 400), pixelScale: 1.0, systemDark: true) { s, _ in
            var page: El<Modal> = col().size(400.0, 400.0)
            if s.behind {
                page = page.child(col().key("behind").role(.dialog).size(60.0, 60.0).onEscape { s, _ in s.behind = false })
            }
            if s.modal {
                var dialog: El<Modal> = col().key("dialog").size(200.0, 200.0).modal(clickOutside: false) { s in s.modal = false }
                    .child(el().key("in-dialog").focusable(true).size(20.0, 20.0))
                if s.inside {
                    dialog = dialog.child(col().key("inside").role(.dialog).size(60.0, 60.0).onEscape { s, _ in s.inside = false })
                }
                page = page.child(dialog)
            }
            return page
        }
        t = 0.0
        _ = rtModal.frame(at: t)
        t += 0.01
        rtModal.update(at: t) { _, tx in tx.focus("in-dialog", focusVisible: true) }
        _ = rtModal.frame(at: t)
        t += 0.01
        _ = rtModal.keyDown(KeyEvent(key: .escape, mods: .none), at: t)
        _ = rtModal.frame(at: t)
        #expect(!rtModal.state.inside && rtModal.state.modal && rtModal.state.behind, "surface in modal closes first")
        t += 0.01
        _ = rtModal.keyDown(KeyEvent(key: .escape, mods: .none), at: t)
        _ = rtModal.frame(at: t)
        #expect(!rtModal.state.modal && rtModal.state.behind, "then modal closes; surface behind waits")
    }

    @Test("popover_focus opt-in Cx.focusIntoPopovers vs click vs default (tests/integration/popover_focus.rs)")
    func popoverFocusOptInAndDefault() throws {
        struct State { var open = false }
        let k = Kit.neutral(dark: true)
        func buildView(_ s: State, _ cx: Cx<State>) -> El<State> {
            var layer: [El<State>] = []
            let trigger: El<State> = Button<State>(key: "open", "Open").onPress { s in s.open = true }.build(k)
            let body = Popover<State>("details")
                .trigger(trigger)
                .open(s.open)
                .onClose { s in s.open = false }
                .child(Button<State>(key: "close", "Close").onPress { s in s.open = false }.build(k))
                .build(kit: k, layer: &layer, cx: cx)
            return RuneKit.root(body, layer)
        }

        // 1. With Cx.focusIntoPopovers(), Space on trigger moves focus inside to "close", and Space returns to "open".
        let rtOptIn = Runtime(state: State(), viewport: Vec2(400, 400), pixelScale: 1.0, systemDark: true) { s, cx in
            cx.focusIntoPopovers()
            return buildView(s, cx)
        }
        var t = 0.0
        _ = rtOptIn.frame(at: t)
        for key in [Key.tab, .space] {
            t += 1.0 / 60.0
            _ = rtOptIn.keyDown(KeyEvent(key: key, mods: .none), at: t)
            _ = rtOptIn.frame(at: t)
        }
        #expect(rtOptIn.state.open)
        #expect(focusedKey(rtOptIn) == "close")
        t += 1.0 / 60.0
        _ = rtOptIn.keyDown(KeyEvent(key: .space, mods: .none), at: t)
        _ = rtOptIn.frame(at: t)
        #expect(!rtOptIn.state.open)
        #expect(focusedKey(rtOptIn) == "open")

        // 2. Click-opened popover leaves focus where click put it (not inside "close").
        let rtClick = Runtime(state: State(), viewport: Vec2(400, 400), pixelScale: 1.0, systemDark: true) { s, cx in
            cx.focusIntoPopovers()
            return buildView(s, cx)
        }
        _ = rtClick.frame(at: 0.0)
        let r = try #require(findRect(rtClick, key: "open"))
        rtClick.pointerDown(at: Vec2(r[0] + 5.0, r[1] + 5.0), at: 0.01)
        rtClick.pointerUp(at: Vec2(r[0] + 5.0, r[1] + 5.0), at: 0.01)
        _ = rtClick.frame(at: 0.02)
        #expect(rtClick.state.open)
        #expect(focusedKey(rtClick) != "close")

        // 3. Default (no Cx.focusIntoPopovers): Space opens popover and focus stays on trigger.
        let rtDef = Runtime(state: State(), viewport: Vec2(400, 400), pixelScale: 1.0, systemDark: true) { s, cx in
            buildView(s, cx)
        }
        t = 0.0
        _ = rtDef.frame(at: t)
        for key in [Key.tab, .space] {
            t += 1.0 / 60.0
            _ = rtDef.keyDown(KeyEvent(key: key, mods: .none), at: t)
            _ = rtDef.frame(at: t)
        }
        #expect(rtDef.state.open)
        #expect(focusedKey(rtDef) == "open")
    }

    // MARK: - 7. Markdown trailingOnLastLine (`53f8eada8`, `markdown/trailing_tests.rs`)

    @Test("markdown_last_paragraph_fits_on_last_line_on_frame1 (markdown/trailing_tests.rs)")
    func markdownLastParagraphFitsOnLastLineOnFrame1() throws {
        struct State {
            var style: MarkdownStyle
            var src: String
        }
        let meta = TextStyle(size: 11.0, weight: 400.0).lh(14.0)
        let state = State(
            style: MarkdownStyle.neutral(dark: true),
            src: "First paragraph here.\n\nShort **closing** line."
        )
        let rt = Runtime(state: state, viewport: Vec2(360, 320), pixelScale: 1.0, systemDark: true) { s, _ in
            let ts: El<State> = text("12:34").key("ts").font(meta)
            return col()
                .w(320.0)
                .p(12.0)
                .gap(16.0)
                .child(Markdown(s.src).render(s.style).key("plain-md"))
                .child(
                    Markdown(s.src)
                        .trailingOnLastLine(8.0, ts)
                        .render(s.style)
                        .key("ts-md")
                )
        }
        _ = rt.frame(at: 0.0)

        let plainR = try #require(findRect(rt, key: "plain-md"))
        let tsMdR = try #require(findRect(rt, key: "ts-md"))
        let tsR = try #require(findRect(rt, key: "ts"))

        #expect(abs(tsMdR[3] - plainR[3]) < 0.5, "fitting trailing timestamp keeps exact frame-1 height: with=\(tsMdR) plain=\(plainR)")
        #expect(abs((tsR[0] + tsR[2]) - (tsMdR[0] + tsMdR[2])) < 0.5, "timestamp sits at trailing edge: ts=\(tsR) md=\(tsMdR)")
        #expect(tsR[1] + tsR[3] <= tsMdR[1] + tsMdR[3] + 0.5, "timestamp sits inside last paragraph line: ts=\(tsR) md=\(tsMdR)")
    }

    @Test("markdown_long_last_line_and_rtl_last_paragraph_drop_to_new_line (markdown/trailing_tests.rs)")
    func markdownLongLastLineAndRtlLastParagraphDropToNewLine() throws {
        struct State {
            var style: MarkdownStyle
            var width: Float
            var longSrc: String
            var rtlSrc: String
        }
        let meta = TextStyle(size: 11.0, weight: 400.0).lh(14.0)
        func view(_ s: State, _: inout Cx<State>) -> El<State> {
            col()
                .w(s.width)
                .gap(12.0)
                .child(Markdown(s.longSrc).render(s.style).key("long-plain"))
                .child(
                    Markdown(s.longSrc)
                        .trailingOnLastLine(8.0, text("12:34").key("long-ts").font(meta))
                        .render(s.style)
                        .key("long-md")
                )
                .child(Markdown(s.rtlSrc).render(s.style).key("rtl-plain"))
                .child(
                    Markdown(s.rtlSrc)
                        .trailingOnLastLine(8.0, text("12:34").key("rtl-ts").font(meta))
                        .render(s.style)
                        .key("rtl-md")
                )
        }

        let style = MarkdownStyle.neutral(dark: true)
        let longSrc = "This closing paragraph fills almost all of the narrow width right up to its edge"
        let rtlSrc = "English intro.\n\nمرحبا بكم"

        var chosenW: Float = 240.0
        for candidate in [Float(180), 190, 200, 210, 220, 230, 240, 250, 260] {
            let probe = Runtime(
                state: State(style: style, width: candidate, longSrc: longSrc, rtlSrc: rtlSrc),
                viewport: Vec2(candidate + 40.0, 480.0),
                pixelScale: 1.0,
                systemDark: true,
                view: view
            )
            _ = probe.frame(at: 0.0)
            let pr = try #require(findRect(probe, key: "long-plain"))
            let mr = try #require(findRect(probe, key: "long-md"))
            if mr[3] > pr[3] + 10.0 {
                chosenW = candidate
                break
            }
        }

        let rt = Runtime(
            state: State(style: style, width: chosenW, longSrc: longSrc, rtlSrc: rtlSrc),
            viewport: Vec2(chosenW + 40.0, 480.0),
            pixelScale: 1.0,
            systemDark: true,
            view: view
        )
        _ = rt.frame(at: 0.0)

        let longPlain = try #require(findRect(rt, key: "long-plain"))
        let longMd = try #require(findRect(rt, key: "long-md"))
        let longTs = try #require(findRect(rt, key: "long-ts"))
        #expect(abs(longMd[3] - (longPlain[3] + longTs[3])) < 0.5, "long last line drops timestamp to new line on frame 1")
        #expect(abs((longTs[0] + longTs[2]) - (longMd[0] + longMd[2])) < 0.5, "dropped timestamp stays trailing-aligned")

        let rtlPlain = try #require(findRect(rt, key: "rtl-plain"))
        let rtlMd = try #require(findRect(rt, key: "rtl-md"))
        let rtlTs = try #require(findRect(rt, key: "rtl-ts"))
        #expect(abs(rtlMd[3] - (rtlPlain[3] + rtlTs[3])) < 0.5, "RTL last paragraph drops timestamp to its own line")
    }

    @Test("markdown_non_paragraph_last_blocks_and_empty_place_trailing_row_below (markdown/trailing_tests.rs)")
    func markdownNonParagraphLastBlocksAndEmptyPlaceTrailingRowBelow() throws {
        struct State {
            var style: MarkdownStyle
            var src: String
        }
        let meta = TextStyle(size: 11.0, weight: 400.0).lh(14.0)
        let style = MarkdownStyle.neutral(dark: true)
        let cases: [(String, String)] = [
            ("code", "Intro\n\n```rust\nlet x = 1;\n```"),
            ("list", "- item one\n- item two"),
            ("table", "| A | B |\n| --- | --- |\n| 1 | 2 |"),
            ("quote", "> quoted line"),
            ("empty", ""),
        ]
        for (name, src) in cases {
            let rt = Runtime(
                state: State(style: style, src: src),
                viewport: Vec2(340, 320),
                pixelScale: 1.0,
                systemDark: true
            ) { s, _ in
                col()
                    .w(300.0)
                    .p(12.0)
                    .gap(12.0)
                    .child(Markdown(s.src).render(s.style).key("plain"))
                    .child(
                        Markdown(s.src)
                            .trailingOnLastLine(8.0, text("12:34").key("ts").font(meta))
                            .render(s.style)
                            .key("with-ts")
                    )
            }
            _ = rt.frame(at: 0.0)
            let plain = try #require(findRect(rt, key: "plain"))
            let withTs = try #require(findRect(rt, key: "with-ts"))
            let ts = try #require(findRect(rt, key: "ts"))
            #expect(withTs[3] >= plain[3] + ts[3] - 0.5, "\(name): trailing row placed below block")
            #expect(abs((ts[0] + ts[2]) - (withTs[0] + withTs[2])) < 0.5, "\(name): fallback trailing row aligned to trailing edge")
            #expect(ts[1] >= withTs[1] + plain[3] - 0.5, "\(name): fallback trailing row sits below last block")
        }
    }

    @Test("markdown_trailing_element_receives_pointer_press (markdown/trailing_tests.rs)")
    func markdownTrailingElementReceivesPointerPress() throws {
        struct State {
            var style: MarkdownStyle
            var clicks = 0
        }
        let meta = TextStyle(size: 11.0, weight: 400.0).lh(14.0)
        let rt = Runtime(
            state: State(style: MarkdownStyle.neutral(dark: true)),
            viewport: Vec2(340, 160),
            pixelScale: 1.0,
            systemDark: true
        ) { s, _ in
            let btn: El<State> = row()
                .key("ts-click")
                .onClick { s, _ in s.clicks += 1 }
                .child(text("12:34").font(meta))
            return col().w(300.0).p(12.0).child(
                Markdown("Hello from **Markdown**!")
                    .selectable(true)
                    .trailingOnLastLine(8.0, btn)
                    .render(s.style)
            )
        }
        _ = rt.frame(at: 0.0)
        let r = try #require(findRect(rt, key: "ts-click"))
        let pt = Vec2(r[0] + r[2] * 0.5, r[1] + r[3] * 0.5)
        rt.pointerDown(at: pt, at: 0.01)
        rt.pointerUp(at: pt, at: 0.01)
        _ = rt.frame(at: 0.02)
        #expect(rt.state.clicks == 1, "trailing element inside selectable Markdown handles clicks")
    }

    // MARK: - 8. Table viewportKey, ListNav typeSelect, TreeView findCI, MarkdownFind ASCII buffer (`7906ba6b5`)

    @Test("TableState precomputes viewportKey and selectors when keyed (containers/table.rs)")
    func tableStateViewportKey() {
        let st = TableState()
        #expect(st.viewportKey == "table-viewport")
        #expect(st.viewportSelector == "table/table-viewport")
        let keyed = st.key("log-table")
        #expect(keyed.key == "log-table")
        #expect(keyed.viewportKey == "log-table-viewport")
        #expect(keyed.viewportSelector == "log-table/log-table-viewport")
        #expect(keyed.scrollBarViewportSelector == "log-table/log-table-viewport-scroll-area/log-table-viewport")
    }

    @Test("kitTypeSelect matches ASCII case-insensitively and folds non-ASCII labels (list_nav.rs)")
    func typeSelectAsciiAndNonAscii() {
        let asciiRows = ["Alpha", "BETA", "gamma"]
        #expect(kitTypeSelect(prefix: "bet", at: nil, len: asciiRows.count) { asciiRows[$0] } == 1)
        #expect(kitTypeSelect(prefix: "GAMMA", at: nil, len: asciiRows.count) { asciiRows[$0] } == 2)
        #expect(kitTypeSelect(prefix: "delta", at: nil, len: asciiRows.count) { asciiRows[$0] } == nil)
        #expect(kitTypeSelect(prefix: "alphabet", at: nil, len: asciiRows.count) { asciiRows[$0] } == nil)

        let intlRows = ["Éclair", "ñandú", "Zebra"]
        #expect(kitTypeSelect(prefix: "écl", at: nil, len: intlRows.count) { intlRows[$0] } == 0)
        #expect(kitTypeSelect(prefix: "ñan", at: nil, len: intlRows.count) { intlRows[$0] } == 1)
        #expect(kitTypeSelect(prefix: "éé", at: 0, len: intlRows.count) { intlRows[$0] } == 0)
    }

    @Test("TreeRowItem.findCI finds ASCII without lowercasing and maps non-ASCII byte ranges (tree/view.rs)")
    func treeFindCiAsciiAndNonAscii() throws {
        func byteRange(_ s: String, _ q: String) -> Range<Int>? {
            guard let r = TreeRowItem<Void>.findCI(s, q) else { return nil }
            let lo = s.utf8.distance(from: s.startIndex, to: r.lowerBound)
            let hi = s.utf8.distance(from: s.startIndex, to: r.upperBound)
            return lo..<hi
        }
        #expect(byteRange("Hello", "ell") == 1..<4)
        #expect(byteRange("Hello", "ELL") == 1..<4)
        #expect(byteRange("Hello", "") == 0..<0)
        #expect(byteRange("Hello", "zzz") == nil)
        #expect(byteRange("Hi", "hello") == nil)

        #expect(byteRange("Ärger", "ger") == 3..<6)
        #expect(byteRange("Ärger", "ÄR") == 0..<3)
    }

    @Test("MarkdownFind and MarkdownRendered reuse lowercase scratch buffer across multi-block ASCII and Unicode docs")
    func markdownFindAndRenderedMultiBlockParity() {
        let src = "Alpha beta\n\nGAMMA alpha\n\nδelta ALPHA\n\nοσος and ΟΣΟΣ"
        let direct = Markdown(src).findRanges("alpha", caseSensitivity: .insensitive)
        let rendered = MarkdownRendered(src).find(src, "alpha", .insensitive)
        #expect(direct.count == 3)
        #expect(direct == rendered)

        let sigmaDirect = Markdown(src).findRanges("οσος", caseSensitivity: .insensitive)
        let sigmaRendered = MarkdownRendered(src).find(src, "οσος", .insensitive)
        #expect(sigmaDirect.count == 2)
        #expect(sigmaDirect == sigmaRendered)
    }

    // MARK: - 9. ScrollBar in Growth Row (`9dd607051`, `scroll_bar/motion_tests.rs`)

    @Test("scroll_bar_in_growth_row_keeps_thumb_in_track_across_commits (scroll_bar/motion_tests.rs)")
    func scrollBarInGrowthRowKeepsThumbInTrackAcrossCommits() throws {
        let k = Kit.neutral(dark: true)
        let rt = Runtime(state: 0, viewport: Vec2(240, 240), pixelScale: 1.0, systemDark: true) { d, _ in
            let rows: [El<Int>] = (0..<12).map { idx in
                if idx == 0 {
                    let style = KitScrollBarStyle.scrollView(k).hoverTarget()
                    let inner: El<Int> = col()
                        .key("inner-scroll")
                        .wFull()
                        .h(120.0)
                        .scroll(ScrollSpec(stickBottom: false))
                        .child(col().children((0..<30).map { i in el().key("item\(i)").wFull().h(24.0) }))
                        .scrollBarStyled(style)
                    return col()
                        .key("row-0")
                        .wFull()
                        .child(text("delta " + String(repeating: "x ", count: d + 1)))
                        .child(inner)
                        .scrollBarHover("inner-scroll")
                } else {
                    return el().key("row-\(idx)").wFull().h(160.0)
                }
            }
            // Use eager `.virtualize(160.0)` here because `Rune.Runtime.applyBindPaths` currently runs
            // before `expandVirtualSubtrees` (so `El.bindPath` inside indexed `virtualRows` closures
            // isn't expanded yet); this still exercises the exact virtualized growth-row `liveRect` fix.
            let stack: El<Int> = col()
                .key("stack")
                .wFull()
                .growth(GrowthSpec())
                .virtualize(160.0)
                .children(rows)
            return col().size(240.0, 240.0).child(
                col()
                    .key("outer-scroll")
                    .wFull()
                    .hFull()
                    .scroll(ScrollSpec(stickBottom: false))
                    .child(stack)
            )
        }
        rt.setLiveWaker {}
        var now = 0.0
        for _ in 0..<60 { now += 1.0 / 60.0; _ = rt.frame(at: now) }

        let innerR = try #require(findRect(rt, key: "inner-scroll"))
        let pt = Vec2(innerR[0] + 40.0, innerR[1] + 40.0)
        rt.pointerMove(to: pt, at: now)
        for _ in 0..<8 {
            rt.wheel(WheelEvent(dy: -60.0), at: pt, now: now)
            now += 1.0 / 60.0
            _ = rt.frame(at: now)
        }
        for _ in 0..<60 { now += 1.0 / 60.0; _ = rt.frame(at: now) }

        let track0 = try #require(findRect(rt, key: "scroll-bar"))
        let slot0 = try #require(findRect(rt, key: "thumb-slot"))
        let rel0 = slot0[1] - track0[1]
        #expect((try #require(findElement(rt, key: "scroll-bar"))).opacity > 0.5, "bar must be visible")
        #expect(rel0 > 20.0, "thumb must sit down the track before the commit: \(rel0)")

        // Streaming text commits inside the virtual growth row must not throw the thumb out of its track.
        for step in 1...5 {
            now += 1.0 / 60.0
            rt.update(at: now) { d, _ in d = step * 8 }
            for f in 0..<6 {
                now += 1.0 / 60.0
                _ = rt.frame(at: now)
                let track = try #require(findRect(rt, key: "scroll-bar"))
                let slot = try #require(findRect(rt, key: "thumb-slot"))
                let rel = slot[1] - track[1]
                #expect(
                    abs(rel - rel0) < 0.5 && slot[1] >= track[1] - 0.5 && slot[1] + slot[3] <= track[1] + track[3] + 0.5,
                    "step \(step) frame \(f): thumb-slot jumped out of track (rel=\(rel), expected=\(rel0))"
                )
            }
        }

        // Scrolling the outer virtual list must also keep the thumb anchored in its track.
        rt.wheel(WheelEvent(dy: -30.0), at: Vec2(10.0, 220.0), now: now)
        for f in 0..<12 {
            now += 1.0 / 60.0
            _ = rt.frame(at: now)
            let track = try #require(findRect(rt, key: "scroll-bar"))
            let slot = try #require(findRect(rt, key: "thumb-slot"))
            let rel = slot[1] - track[1]
            #expect(
                abs(rel - rel0) < 0.5 && slot[1] >= track[1] - 0.5 && slot[1] + slot[3] <= track[1] + track[3] + 0.5,
                "outer scroll frame \(f): thumb-slot jumped out of track (rel=\(rel), expected=\(rel0))"
            )
        }
    }

    // MARK: - 10. Markdown List-Item A11y (`6ddc08e2e`, `tests/a11y/docs.rs`)

    @Test("Markdown list-item reads through its child text without duplicating name (tests/a11y/docs.rs)")
    func markdownListItemReadsThroughChildText() throws {
        struct Empty {}
        let k = Kit.neutral(dark: true)
        let rt = Runtime(state: Empty(), viewport: Vec2(400, 300), pixelScale: 1.0, systemDark: true) { _, _ in
            Markdown("- Faster start\n- Smaller downloads\n\n1. Update\n2. Restart").build(k)
        }
        _ = rt.frame(at: 0.0)
        let tree = rt.accessibilitySnapshot()
        let items = allA11yNodes(tree, role: .listItem)
        #expect(items.count == 4)
        let first = try #require(items.first)
        #expect(first.label == nil || first.label?.isEmpty == true, "unfocused list-item does not duplicate its child text as its own name: \(String(describing: first.label))")
        func containsText(_ node: AccessibilityNode, _ target: String) -> Bool {
            if node.label == target { return true }
            return node.children.contains { containsText($0, target) }
        }
        #expect(containsText(first, "Faster start"), "list-item exposes 'Faster start' through its text descendant")
    }
}
