#if !RuneKitCoreOnly || RuneKitCodeEditor
import Foundation
import Testing
@testable import RuneKit
@testable import Rune

/// Ports `crates/rune-kit/src/code_editor/tests.rs` (upstream `9c9667f5c`).
@MainActor
@Suite("Sync 3355 Kit CodeEditor (upstream 9c9667f5c code_editor/tests.rs)")
struct Sync3355KitCodeEditorTests {

    // MARK: - Helpers

    private func find<S>(_ rt: Runtime<S>, _ key: String) -> ElementInfo? {
        rt.elements().first { !$0.exiting && $0.key == key }
    }

    private func findText<S>(_ rt: Runtime<S>, _ key: String) -> String {
        guard let text = find(rt, key)?.text else {
            Issue.record("no text on element \(key)")
            return ""
        }
        return text
    }

    private func isFocused<S>(_ rt: Runtime<S>, _ key: String = "input") -> Bool {
        rt.elements().contains { !$0.exiting && $0.focused && $0.key == key }
    }

    private func frame<S>(_ rt: Runtime<S>) {
        _ = rt.frame(at: 0.0)
    }

    private func press<S>(_ rt: Runtime<S>, _ key: Key) {
        _ = rt.keyDown(KeyEvent(key: key, mods: .none), at: 0.0)
        frame(rt)
    }

    private func pressShift<S>(_ rt: Runtime<S>, _ key: Key) {
        _ = rt.keyDown(KeyEvent(key: key, mods: Mods(shift: true)), at: 0.0)
        frame(rt)
    }

    private func pressPrimary<S>(_ rt: Runtime<S>, _ key: Key) {
        #if os(macOS) || os(iOS) || os(tvOS) || os(visionOS)
        let mods = Mods(cmd: true, logo: true)
        #else
        let mods = Mods(ctrl: true, cmd: true)
        #endif
        _ = rt.keyDown(KeyEvent(key: key, mods: mods), at: 0.0)
        frame(rt)
    }

    private func focusInput<S>(_ rt: Runtime<S>) {
        guard let r = find(rt, "input")?.rect else {
            Issue.record("input element")
            return
        }
        rt.pointerDown(at: Vec2(r[0] + 4.0, r[1] + 4.0), at: 0.0)
        rt.pointerUp(at: Vec2(r[0] + 4.0, r[1] + 4.0), at: 0.0)
        frame(rt)
    }

    private var monoLinePx: Float { Kit.neutral(dark: true).ty.mono.resolvedLineHeight }

    private func sel(_ e: TextEdit) -> [Int] {
        [e.ceRange.0, e.ceRange.1]
    }

    // MARK: - Tests

    @Test("gutter_renders_line_numbers_aligned_and_toggles_off")
    func gutterRendersLineNumbersAlignedAndTogglesOff() throws {
        struct S {
            var code: TextEdit
            var showNumbers: Bool
            var showActive: Bool
        }
        var code = TextEdit("let a = 1;\nlet b = 2;\nlet c = 3;")
        code.setCaret(0)
        let rt = Runtime(state: S(code: code, showNumbers: true, showActive: true), viewport: Vec2(400, 240), pixelScale: 1.0, systemDark: true) { s, cx in
            let k = Kit.neutral(dark: true)
            return col().p(8.0).child(
                CodeEditor<S>(s.code)
                    .label("Code")
                    .width(320.0)
                    .rows(5)
                    .lineNumbers(s.showNumbers)
                    .highlightActiveLine(s.showActive)
                    .onEdit(\.code)
                    .build(k, cx: cx)
                    .key("ed")
            )
        }
        frame(rt)

        let linePx = monoLinePx
        #expect(findText(rt, "gutter-numbers") == "1\n2\n3")

        let gActive = try #require(find(rt, "gutter-active-line")).rect
        let cActive = try #require(find(rt, "active-line")).rect
        #expect(abs(gActive[1] - cActive[1]) < 0.5, "gutter & code active bands share y")
        #expect(abs(gActive[3] - linePx) < 0.5)
        #expect(abs(cActive[3] - linePx) < 0.5)

        // Move caret to line 2 (index 1): active bands shift down by exactly one line height.
        let y0 = cActive[1]
        rt.update { s, _ in s.code.setCaret(11) }
        frame(rt)
        let gActive1 = try #require(find(rt, "gutter-active-line")).rect
        let cActive1 = try #require(find(rt, "active-line")).rect
        #expect(abs(cActive1[1] - (y0 + linePx)) < 0.5)
        #expect(abs(gActive1[1] - cActive1[1]) < 0.5)

        // Empty middle line still gets a full active-line band.
        rt.update { s, _ in
            s.code.replaceText("a\n\nb")
            s.code.setCaret(2)
        }
        frame(rt)
        #expect(findText(rt, "gutter-numbers") == "1\n2\n3")
        #expect(abs(try #require(find(rt, "active-line")).rect[1] - (y0 + linePx)) < 0.5)

        // Trailing newline adds a numbered empty line.
        rt.update { s, _ in s.code.replaceText("a\n") }
        frame(rt)
        #expect(findText(rt, "gutter-numbers") == "1\n2")

        // Empty buffer still shows line 1.
        rt.update { s, _ in s.code.replaceText("") }
        frame(rt)
        #expect(findText(rt, "gutter-numbers") == "1")

        // Toggling lineNumbers(false) removes gutter, highlightActiveLine(false) removes bands.
        rt.update { s, tx in
            s.showNumbers = false
            s.showActive = false
            tx.instant()
        }
        frame(rt)
        #expect(find(rt, "gutter") == nil)
        #expect(find(rt, "active-line") == nil)
    }

    @Test("soft_wrapped_lines_align_gutter_and_active_band")
    func softWrappedLinesAlignGutterAndActiveBand() throws {
        struct S {
            var code: TextEdit
            var fixedWidth: Float?
        }
        let longFirst = "let very_long_identifier = compute_value(alpha, beta, gamma);"
        var code = TextEdit("\(longFirst)\nlet second = 2;")
        code.setCaret(0)
        let rt = Runtime(state: S(code: code, fixedWidth: 180.0), viewport: Vec2(240, 260), pixelScale: 1.0, systemDark: true) { s, cx in
            let k = Kit.neutral(dark: true)
            return col().w(180.0).child(
                CodeEditor<S>(s.code)
                    .label("Wrapped code")
                    .width(s.fixedWidth)
                    .wrap(true)
                    .rows(6)
                    .onEdit(\.code)
                    .build(k, cx: cx)
            )
        }
        frame(rt)
        frame(rt)

        let linePx = monoLinePx
        let gutter = findText(rt, "gutter-numbers")
        // Line 1 wraps across multiple visual rows, inserting blank continuation lines before '2'.
        #expect(gutter.hasPrefix("1\n\n"), "expected continuation newlines for wrapped line 1, got \(gutter.debugDescription)")
        #expect(gutter.hasSuffix("\n2"), "expected line 2 after continuations, got \(gutter.debugDescription)")
        let wrappedRows = gutter.filter { $0 == "\n" }.count
        #expect(wrappedRows >= 2)

        // Active-line highlight on wrapped line 1 spans all its visual rows.
        let active1 = try #require(find(rt, "active-line")).rect
        let gActive1 = try #require(find(rt, "gutter-active-line")).rect
        #expect(abs(active1[3] - Float(wrappedRows) * linePx) < 0.5)
        #expect(abs(gActive1[3] - active1[3]) < 0.5)

        // Moving caret to line 2 positions the active band right below all wrapped rows of line 1.
        rt.update { s, _ in s.code.setCaret(longFirst.utf8.count + 1) }
        frame(rt)
        let active2 = try #require(find(rt, "active-line")).rect
        #expect(abs(active2[1] - (active1[1] + active1[3])) < 0.5)
        #expect(abs(active2[3] - linePx) < 0.5)

        // Flex-width (width(nil)) also aligns after layout measurement.
        rt.update { s, tx in
            s.fixedWidth = nil
            tx.instant()
        }
        frame(rt)
        frame(rt)
        let flexGutter = findText(rt, "gutter-numbers")
        let inpR = find(rt, "input")?.rect ?? []
        let paneR = find(rt, "code-pane")?.rect ?? []
        #expect(flexGutter.hasPrefix("1\n\n"), "flex wrapped gutter: \(flexGutter.debugDescription), input=\(inpR), pane=\(paneR)")
    }

    @Test("tab_and_shift_tab_indent_outdent_single_and_multiline")
    func tabAndShiftTabIndentOutdentSingleAndMultiline() {
        // Single caret tab-stop alignment with Spaces(4).
        var e = TextEdit("ab")
        e.setCaret(2)
        indentSelection(&e, .spaces(4))
        #expect(e.text == "ab  ")
        #expect(e.cursor == 4)

        // Single caret with Tabs.
        e = TextEdit("x")
        e.setCaret(0)
        indentSelection(&e, .tabs)
        #expect(e.text == "\tx")
        #expect(e.cursor == 1)

        // Single-line selection indent & outdent.
        e = TextEdit("alpha")
        e.setSelection(anchor: 0, focus: 5)
        indentSelection(&e, .spaces(2))
        #expect(e.text == "  alpha")
        #expect(sel(e) == [0, 7])
        #expect(outdentSelection(&e, .spaces(2)))
        #expect(e.text == "alpha")
        #expect(sel(e) == [0, 5])

        // Multi-line selection indent, trailing-newline boundary, outdent, and single-step undo.
        e = TextEdit("one\ntwo\nthree")
        e.setSelection(anchor: 0, focus: 8) // "one\ntwo\n" — must NOT indent "three"
        indentSelection(&e, .spaces(4))
        #expect(e.text == "    one\n    two\nthree")
        #expect(sel(e) == [0, 16])
        e.undo()
        #expect(e.text == "one\ntwo\nthree")

        // Outdent handles mixed partial spaces and leading tabs across multiple lines.
        e = TextEdit("  one\n\ttwo\n      three")
        e.setSelection(anchor: 2, focus: e.text.utf8.count)
        #expect(outdentSelection(&e, .spaces(4)))
        #expect(e.text == "one\ntwo\n  three")
        // Outdenting when no line has leading whitespace returns false.
        e = TextEdit("plain")
        e.setCaret(3)
        #expect(!outdentSelection(&e, .spaces(4)))

        // IndentStyle defaults and units (`edit.rs::IndentStyle`).
        #expect(IndentStyle() == .spaces(4))
        #expect(IndentStyle.spaces(0).width == 1)
        #expect(IndentStyle.tabs.width == 4)
        #expect(IndentStyle.spaces(0).unit == " ")
        #expect(IndentStyle.tabs.unit == "\t")
    }

    @Test("runtime_tab_indents_and_fires_on_change_while_opt_out_moves_focus")
    func runtimeTabIndentsAndFiresOnChangeWhileOptOutMovesFocus() {
        struct S {
            var code: TextEdit
            var changes: Int
            var indentTab: Bool
        }
        let rt = Runtime(state: S(code: TextEdit("a\nb"), changes: 0, indentTab: true), viewport: Vec2(360, 260), pixelScale: 1.0, systemDark: true) { s, cx in
            let k = Kit.neutral(dark: true)
            return col()
                .gap(8.0)
                .child(
                    CodeEditor<S>(s.code)
                        .tabWidth(2)
                        .indentWithTab(s.indentTab)
                        .onEdit(\.code)
                        .onChange { s, _ in s.changes += 1 }
                        .build(k, cx: cx)
                )
                .child(Button<S>(key: "next-btn", "Next").build(k))
        }
        frame(rt)
        focusInput(rt)
        rt.update { s, _ in s.code.setSelection(anchor: 0, focus: 3) }
        frame(rt)

        press(rt, .tab)
        #expect(rt.state.code.text == "  a\n  b")
        #expect(rt.state.changes == 1)
        #expect(isFocused(rt), "Tab must keep focus in editor when indentWithTab is on")

        pressShift(rt, .tab)
        #expect(rt.state.code.text == "a\nb")
        #expect(rt.state.changes == 2)

        // With indentWithTab(false), Tab moves focus away to Next button.
        rt.update { s, _ in s.indentTab = false }
        frame(rt)
        press(rt, .tab)
        #expect(!isFocused(rt), "Tab moves focus out when indentWithTab is false")
        #expect(rt.state.code.text == "a\nb")
    }

    @Test("auto_indent_on_enter_and_cmd_enter_submit")
    func autoIndentOnEnterAndCmdEnterSubmit() {
        // Preserves current leading whitespace.
        var e = TextEdit("    let x = 1;")
        e.setCaret(e.text.utf8.count)
        autoIndentEnter(&e, .spaces(4))
        #expect(e.text == "    let x = 1;\n    ")

        // Adds one indent level after opening brace or colon.
        e = TextEdit("  if ok:")
        e.setCaret(e.text.utf8.count)
        autoIndentEnter(&e, .spaces(2))
        #expect(e.text == "  if ok:\n    ")

        // Splits adjacent bracket pair {|} onto its own indented middle line.
        e = TextEdit("  fn main() {}")
        e.setCaret(13) // between '{' and '}'
        autoIndentEnter(&e, .spaces(4))
        #expect(e.text == "  fn main() {\n      \n  }")
        #expect(e.cursor == 20)

        // Caret in the middle of leading spaces only copies indent before caret.
        e = TextEdit("    abc")
        e.setCaret(2)
        autoIndentEnter(&e, .spaces(4))
        #expect(e.text == "  \n    abc")

        // Runtime: plain Enter auto-indents, Cmd/Ctrl+Enter submits, autoIndent(false) inserts plain newline.
        struct S {
            var code: TextEdit
            var submitted: Int
            var auto: Bool
        }
        var code = TextEdit("    hi")
        code.setCaret(6)
        let rt = Runtime(state: S(code: code, submitted: 0, auto: true), viewport: Vec2(360, 220), pixelScale: 1.0, systemDark: true) { s, cx in
            let k = Kit.neutral(dark: true)
            return CodeEditor<S>(s.code)
                .autoIndent(s.auto)
                .onEdit(\.code)
                .onSubmit { s, _ in s.submitted += 1 }
                .build(k, cx: cx)
        }
        frame(rt)
        focusInput(rt)
        rt.update { s, _ in s.code.setCaret(6) }
        frame(rt)

        press(rt, .enter)
        #expect(rt.state.code.text == "    hi\n    ")
        #expect(rt.state.submitted == 0)

        pressPrimary(rt, .enter)
        #expect(rt.state.submitted == 1)

        rt.update { s, _ in
            s.auto = false
            s.code.replaceText("    plain")
            s.code.setCaret(9)
        }
        frame(rt)
        press(rt, .enter)
        #expect(rt.state.code.text == "    plain\n")
    }

    @Test("bracket_matching_and_opt_in_auto_close_pairs")
    func bracketMatchingAndOptInAutoClosePairs() {
        // Unit checks for bracket matching including nested pairs, strings, and Rust lifetimes.
        let rust = "fn f<'a>(s: &'a str) { let v = [\"}\", ')', (1 + 2)]; }"
        let bytes = Array(rust.utf8)
        let openBrace = bytes.firstIndex(of: UInt8(ascii: "{"))!
        let closeBrace = bytes.lastIndex(of: UInt8(ascii: "}"))!
        #expect(matchBracket(rust, openBrace).map { [$0.0, $0.1] } == [openBrace, closeBrace])
        #expect(matchBracket(rust, closeBrace + 1).map { [$0.0, $0.1] } == [openBrace, closeBrace])
        #expect(matchBracket("((unclosed", 0).map { [$0.0, $0.1] } == nil)

        // Runtime: matching bracket emits paint-only TextHighlights; autoClosePairs is opt-in.
        struct S {
            var code: TextEdit
            var autoClose: Bool
        }
        let rt = Runtime(state: S(code: TextEdit(""), autoClose: false), viewport: Vec2(360, 200), pixelScale: 1.0, systemDark: true) { s, cx in
            let k = Kit.neutral(dark: true)
            return CodeEditor<S>(s.code)
                .autoClosePairs(s.autoClose)
                .onEdit(\.code)
                .build(k, cx: cx)
        }
        frame(rt)
        focusInput(rt)

        // Off by default: typing '(' inserts only '('.
        press(rt, .text("("))
        #expect(rt.state.code.text == "(")

        // Opt-in: typing '(' inserts '()' with caret between, typing ')' overtypes, Backspace deletes pair.
        rt.update { s, _ in
            s.autoClose = true
            s.code.replaceText("")
        }
        frame(rt)
        press(rt, .text("("))
        #expect(rt.state.code.text == "()")
        #expect(rt.state.code.cursor == 1)
        press(rt, .text(")"))
        #expect(rt.state.code.text == "()")
        #expect(rt.state.code.cursor == 2)

        // Caret between empty pair: Backspace removes both.
        rt.update { s, _ in s.code.setCaret(1) }
        frame(rt)
        press(rt, .backspace)
        #expect(rt.state.code.text == "")

        // Non-empty selection wraps cleanly in quotes.
        rt.update { s, _ in
            s.code.replaceText("word")
            s.code.setSelection(anchor: 0, focus: 4)
        }
        frame(rt)
        press(rt, .text("\""))
        #expect(rt.state.code.text == "\"word\"")
        #expect(sel(rt.state.code) == [1, 5])

        // Apostrophe after identifier does NOT auto-close.
        rt.update { s, _ in
            s.code.replaceText("don")
            s.code.setCaret(3)
        }
        frame(rt)
        press(rt, .text("'"))
        #expect(rt.state.code.text == "don'")
    }

    @Test("custom_span_highlighter_caches_per_revision_and_merges_user_spans")
    func customSpanHighlighterCachesPerRevisionAndMergesUserSpans() {
        final class Calls: @unchecked Sendable { var n = 0 }
        let calls = Calls()

        struct S {
            var code: TextEdit
            var key: UInt32
            var calls: Calls
        }
        let rt = Runtime(state: S(code: TextEdit("SELECT 1;"), key: 1, calls: calls), viewport: Vec2(360, 200), pixelScale: 1.0, systemDark: true) { s, cx in
            let k = Kit.neutral(dark: true)
            let counter = s.calls
            return CodeEditor<S>(s.code)
                .highlightSpans { src in
                    counter.n += 1
                    guard let r = src.range(of: "SELECT") else { return [] }
                    let i = src.utf8.distance(from: src.utf8.startIndex, to: r.lowerBound)
                    return [RichSpan(i..<(i + 6)).color(Color(r: 0.4, g: 0.7, b: 1.0, a: 1.0))]
                }
                .highlightKey(s.key)
                .spans([RichSpan(0..<1).bold()])
                .onEdit(\.code)
                .build(k, cx: cx)
        }
        frame(rt)
        #expect(calls.n == 1)

        // Moving the caret rebuilds the view but hits the span cache without re-invoking the callback.
        rt.update { s, _ in s.code.setCaret(4) }
        frame(rt)
        #expect(calls.n == 1, "caret move must not re-run highlighter")

        // Changing highlightKey invalidates the cache.
        rt.update { s, _ in s.key = 2 }
        frame(rt)
        #expect(calls.n == 2)

        // Editing text invalidates the cache and re-highlights once.
        rt.update { s, _ in s.code.replaceText("SELECT 2;") }
        frame(rt)
        #expect(calls.n == 3)
    }

    private func hasGlyph(colored kw: SIMD4<Float>, fills: [SIMD4<Float>]) -> Bool {
        fills.contains { f in
            abs(f.x - kw.x) < 0.02 && abs(f.y - kw.y) < 0.02 && abs(f.z - kw.z) < 0.02
        }
    }

    @Test("highlight_with_custom_syntax_highlighter_works_without_builtin_lang")
    func highlightWithCustomSyntaxHighlighterWorksWithoutBuiltinLang() {
        struct S { var code: TextEdit }
        let rt = Runtime(state: S(code: TextEdit("LET x = 1")), viewport: Vec2(320, 180), pixelScale: 1.0, systemDark: true) { s, cx in
            let k = Kit.neutral(dark: true)
            return CodeEditor<S>(s.code)
                .language("toy")
                .highlightWith { lang, src in
                    if lang == "toy" && src.hasPrefix("LET") {
                        return [SyntaxHighlight(range: 0..<3, paint: .kind(.keyword))]
                    }
                    return []
                }
                .build(k, cx: cx)
        }
        let scene = rt.frame(at: 0.0)
        let fills = scene.primitives.filter { $0.kind == .glyph }.map(\.fill)
        let kw = SyntaxTheme.fromKit(Kit.neutral(dark: true)).color(for: .keyword).simd4(srgb: scene.srgbBlend)
        // CodeEditor resolves the custom highlighter into a keyword-coloured span over `LET`.
        let theme = SyntaxTheme.fromKit(Kit.neutral(dark: true))
        let resolved = CodeEditorHighlight.resolveSpans(
            .syntax(SyntaxHighlighter { lang, src in
                lang == "toy" && src.hasPrefix("LET") ? [SyntaxHighlight(range: 0..<3, paint: .kind(.keyword))] : []
            }),
            "toy", theme, "LET x = 1"
        )
        #expect(resolved.contains { $0.byteRange == 0..<3 && $0.color == theme.color(for: .keyword) })
        #expect(hasGlyph(colored: kw, fills: fills), "custom highlightWith should colour keyword glyphs")
    }

    @Test("builtin_rune_highlights_colours_rust_keywords")
    func builtinRuneHighlightsColoursRustKeywords() {
        struct S { var code: TextEdit }
        let rt = Runtime(state: S(code: TextEdit("fn main() { let x = 42; }")), viewport: Vec2(360, 180), pixelScale: 1.0, systemDark: true) { s, cx in
            let k = Kit.neutral(dark: true)
            return CodeEditor<S>(s.code).language("rust").build(k, cx: cx)
        }
        let scene = rt.frame(at: 0.0)
        let fills = scene.primitives.filter { $0.kind == .glyph }.map(\.fill)
        let kw = SyntaxTheme.fromKit(Kit.neutral(dark: true)).color(for: .keyword).simd4(srgb: scene.srgbBlend)
        let theme = SyntaxTheme.fromKit(Kit.neutral(dark: true))
        let resolved = CodeEditorHighlight.resolveSpans(nil, "rust", theme, "fn main() { let x = 42; }")
        #expect(resolved.contains { $0.color == theme.color(for: .keyword) }, "built-in RuneHighlights resolve Rust keyword spans")
        #expect(hasGlyph(colored: kw, fills: fills), "built-in RuneHighlights should colour Rust keywords")
    }

    @Test("wrap_toggle_switches_horizontal_scroll_viewport_and_wrapping")
    func wrapToggleSwitchesHorizontalScrollViewportAndWrapping() throws {
        struct S {
            var code: TextEdit
            var wrap: Bool
        }
        let longLine = "let very_wide_code_line = alpha + beta + gamma + delta + epsilon;"
        let rt = Runtime(state: S(code: TextEdit(longLine), wrap: false), viewport: Vec2(240, 200), pixelScale: 1.0, systemDark: true) { s, cx in
            let k = Kit.neutral(dark: true)
            return CodeEditor<S>(s.code)
                .width(200.0)
                .wrap(s.wrap)
                .onEdit(\.code)
                .build(k, cx: cx)
        }
        frame(rt)
        let linePx = monoLinePx

        // Default wrap(false): horizontal scroll viewport exists and unwrapped code stays 1 line tall.
        #expect(find(rt, "scroll-x") != nil, "unwrapped editor creates horizontal scroll viewport")
        let inputUnwrapped = try #require(find(rt, "input")).rect
        let scrollX = try #require(find(rt, "scroll-x")).rect
        #expect(inputUnwrapped[2] > scrollX[2], "long unwrapped line overflows scroll-x width")

        // Toggling wrap(true) removes scroll-x and wraps inside viewport width.
        rt.update { s, tx in
            s.wrap = true
            tx.instant()
        }
        frame(rt)
        frame(rt)
        #expect(find(rt, "scroll-x") == nil)
        let activeWrapped = try #require(find(rt, "active-line")).rect
        #expect(activeWrapped[3] >= 2.0 * linePx - 0.5, "wrapped long line spans multiple rows")
    }

    @Test("A submit is an edit action, after user interception and once per press")
    func submitRespectsEditingEligibilityAndRepeat() {
        struct S {
            var code = TextEdit("a + b")
            var consume = false
            var readOnly = false
            var disabled = false
            var submissions = 0
        }
        let rt = Runtime(state: S(), viewport: Vec2(320, 220), pixelScale: 1, systemDark: false) { s, cx in
            CodeEditor<S>(s.code)
                .readOnly(s.readOnly)
                .disabled(s.disabled)
                .onEdit(\.code)
                .onKey { s, _, _ in s.consume }
                .onSubmit { s, _ in s.submissions += 1 }
                .build(Kit.neutral(dark: false), cx: cx)
        }
        frame(rt)
        focusInput(rt)
        #expect(isFocused(rt))
        pressPrimary(rt, .enter)
        #expect(rt.state.submissions == 1)
        #if os(macOS) || os(iOS) || os(tvOS) || os(visionOS)
        let primary = Mods(cmd: true, logo: true)
        #else
        let primary = Mods(ctrl: true, cmd: true)
        #endif
        _ = rt.keyDown(KeyEvent(key: .enter, mods: primary), isRepeat: true, at: 0)
        frame(rt)
        #expect(rt.state.submissions == 1)
        rt.update { s, _ in s.consume = true }
        frame(rt)
        pressPrimary(rt, .enter)
        #expect(rt.state.submissions == 1)
        rt.update { s, _ in
            s.consume = false
            s.readOnly = true
        }
        frame(rt)
        #expect(isFocused(rt))
        pressPrimary(rt, .enter)
        #expect(rt.state.submissions == 1)
        rt.update { s, _ in
            s.readOnly = false
            s.disabled = true
        }
        frame(rt)
        pressPrimary(rt, .enter)
        #expect(rt.state.submissions == 1)
        #expect(rt.state.code.text == "a + b")
    }

    @Test("read_only_allows_selection_and_focus_traversal_without_editing")
    func readOnlyAllowsSelectionAndFocusTraversalWithoutEditing() {
        struct S { var code: TextEdit }
        let rt = Runtime(state: S(code: TextEdit("const X = 1;")), viewport: Vec2(320, 220), pixelScale: 1.0, systemDark: true) { s, cx in
            let k = Kit.neutral(dark: true)
            return col()
                .gap(8.0)
                .child(
                    CodeEditor<S>(s.code)
                        .readOnly(true)
                        .autoClosePairs(true)
                        .onEdit(\.code)
                        .build(k, cx: cx)
                )
                .child(Button<S>(key: "after", "After").build(k))
        }
        frame(rt)
        focusInput(rt)
        #expect(isFocused(rt))

        // Select all still works in read-only mode.
        pressPrimary(rt, .command("a"))
        #expect(rt.state.code.selectedText == "const X = 1;")

        // Typing, Enter, and auto-close pairs are ignored.
        press(rt, .text("("))
        press(rt, .enter)
        #expect(rt.state.code.text == "const X = 1;")

        // Tab moves focus out instead of indenting in read-only mode.
        press(rt, .tab)
        #expect(rt.state.code.text == "const X = 1;")
        #expect(!isFocused(rt))
    }

    @Test("user_on_key_runs_before_builtin_code_keys")
    func userOnKeyRunsBeforeBuiltinCodeKeys() {
        struct S {
            var code: TextEdit
            var intercepted: Int
        }
        let rt = Runtime(state: S(code: TextEdit("abc"), intercepted: 0), viewport: Vec2(320, 180), pixelScale: 1.0, systemDark: true) { s, cx in
            let k = Kit.neutral(dark: true)
            return CodeEditor<S>(s.code)
                .onEdit(\.code)
                .onKey { s, ev, _ in
                    if ev.key == .tab {
                        s.intercepted += 1
                        return true
                    }
                    return false
                }
                .build(k, cx: cx)
        }
        frame(rt)
        focusInput(rt)
        press(rt, .tab)
        #expect(rt.state.intercepted == 1)
        #expect(rt.state.code.text == "abc")
    }
}
#endif
