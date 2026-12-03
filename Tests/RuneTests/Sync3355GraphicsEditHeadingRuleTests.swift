import Foundation
import Testing
@testable import Rune

/// Ports `crates/rune-edit/src/heading_rule_tests.rs` (upstream `3a146c000`, "add heading and
/// horizontal rule paragraph blocks") plus the `tests.rs` / `rich_tests.rs` invariant deltas.
@Suite("Sync3355 Graphics Edit: heading and horizontal rule blocks")
struct Sync3355GraphicsEditHeadingRuleTests {
    private func key(_ k: Key, _ mods: Mods = Mods()) -> KeyEvent { KeyEvent(key: k, mods: mods) }
    private var cmdB: KeyEvent { KeyEvent(key: .command("b"), mods: Mods(cmd: true)) }

    private func lineRange(_ e: TextEdit, _ idx: Int) -> Range<Int> { e.lineRangeUTF8(of: idx) }

    /// `tests.rs::assert_invariants` (heading/rule additions).
    private func assertInvariants(_ e: TextEdit, _ ctx: String) {
        let lines = 1 + e.text.utf8.filter { $0 == 0x0A }.count
        #expect(e.blocks.count == lines, "\(ctx): one block per line")
        #expect(e.blocks.allSatisfy { ($0.listLevel ?? 0) <= Block.maxListLevel }, "\(ctx): list levels")
        #expect(e.blocks.allSatisfy { b in b.headingLevel.map { (1...Block.maxHeadingLevel).contains($0) } ?? true },
                "\(ctx): heading levels")
        if case .heading(let raw) = e.blocks.first(where: \.isHeading) ?? .paragraph {
            #expect((1...Block.maxHeadingLevel).contains(raw), "\(ctx): stored heading level normalized")
        }
        for (idx, blk) in e.blocks.enumerated() where blk == .rule {
            #expect(e.lineRangeUTF8(of: idx).isEmpty, "\(ctx): rule line \(idx) must be empty")
        }
        #expect(zip(e.softBreaks, e.softBreaks.dropFirst()).allSatisfy { $0 < $1 }, "\(ctx): soft breaks sorted")
        #expect(e.softBreaks.allSatisfy { $0 > 0 && $0 < lines }, "\(ctx): soft breaks in range")
        for m in e.richMarks {
            #expect(m.start < m.end && m.end <= e.text.utf8.count, "\(ctx): mark \(m) in range")
            guard m.start < m.end else { continue }
            for line in e.lineIndexOfUTF8(m.start)...e.lineIndexOfUTF8(m.end - 1) {
                #expect(e.blocks[line] != .code, "\(ctx): mark \(m) reaches code line \(line)")
                #expect(e.blocks[line] != .rule, "\(ctx): mark \(m) reaches rule line \(line)")
                if m.mark == .bold {
                    #expect(!e.blocks[line].isHeading, "\(ctx): redundant bold reaches heading line \(line)")
                }
            }
        }
    }

    @Test("heading levels clamp and sameKind distinguishes levels")
    func headingLevelsClampAndSameKindDistinguishesLevels() {
        #expect(Block.heading(0).normalized() == .heading(1))
        #expect(Block.heading(9).normalized() == .heading(Block.maxHeadingLevel))
        #expect(Block.heading(0).headingLevel == 1)
        #expect(Block.heading(3).headingLevel == 3)
        #expect(Block.heading(99).headingLevel == 6)
        #expect(Block.paragraph.headingLevel == nil)
        #expect(Block.heading(2).isHeading && !Block.rule.isHeading)
        #expect(Block.rule.isRule && !Block.heading(1).isRule)

        #expect(Block.heading(1).sameKind(.heading(1)))
        #expect(Block.heading(0).sameKind(.heading(1)))
        #expect(!Block.heading(1).sameKind(.heading(2)))
        #expect(Block.rule.sameKind(.rule))

        // Heading font sizes step down monotonically from H1 to H6.
        let sizes = (1...Block.maxHeadingLevel).map { Block.heading($0).headingSize(baseSize: 14)! }
        #expect(zip(sizes, sizes.dropFirst()).allSatisfy { $0 >= $1 }, "sizes: \(sizes)")
        #expect(sizes[0] > 14 && sizes[1] > sizes[2])
        #expect(Block.paragraph.headingSize(baseSize: 14) == nil)

        // Headings and rules carry no indentation.
        #expect(Block.heading(1).indentPt(fontSize: 14) == 0)
        #expect(Block.rule.indentPt(fontSize: 14) == 0)

        // Clamping applies via fromRichParts.
        let e = TextEdit.fromRichParts(text: "a\nb", blocks: [.heading(0), .heading(99)])
        #expect(e.blocks == [.heading(1), .heading(6)])
    }

    @Test("heading toggle switches levels, resets, and round-trips blocks")
    func headingToggleSwitchesLevelsResetsAndRoundTripsBlocks() {
        var e = TextEdit("Title\nBody", multiline: true).rich()
        e.setCaret(0)
        e.toggleBlock(.heading(1))
        #expect(e.blocks == [.heading(1), .paragraph])
        #expect(e.activeBlock == .heading(1))

        // Toggling Heading(2) on Heading(1) switches to Heading(2) instead of resetting.
        e.toggleBlock(.heading(2))
        #expect(e.blocks == [.heading(2), .paragraph])

        // Toggling Heading(2) again resets to Paragraph.
        e.toggleBlock(.heading(2))
        #expect(e.blocks == [.paragraph, .paragraph])

        // Undo / redo walks cleanly back through the transitions.
        _ = e.undo()
        #expect(e.blocks == [.heading(2), .paragraph])
        _ = e.undo()
        #expect(e.blocks == [.heading(1), .paragraph])
        _ = e.undo()
        #expect(e.blocks == [.paragraph, .paragraph])
        _ = e.redo()
        #expect(e.blocks == [.heading(1), .paragraph])

        // blocks round-trip through fromRichParts.
        let restored = TextEdit.fromRichParts(text: "Title\nBody", blocks: e.blocks)
        #expect(restored.blocks == [.heading(1), .paragraph])
    }

    @Test("a heading reports bold active and ignores the bold toggle while keeping other marks")
    func headingReportsBoldActiveAndIgnoresBoldToggle() {
        var e = TextEdit("Title\nBody", multiline: true).rich()
        e.setCaret(2)
        e.toggleBlock(.heading(1))

        // Caret inside heading reports Bold active.
        #expect(e.hasRichMark(.bold))
        #expect(e.activeRichMarks() == [.bold])

        // Selection inside heading also reports Bold active.
        e.setSelection(anchor: 0, focus: 5)
        #expect(e.hasRichMark(.bold))

        // Toggling/removing/setting Bold on a heading is a no-op and records no undo step.
        let histBefore = e.historyJsonString(maxSteps: 32, maxBytes: 64 * 1024)
        e.toggleMark(.bold)
        e.removeMark(.bold)
        e.setMark(.bold)
        _ = e.handleKey(cmdB)
        #expect(e.hasRichMark(.bold))
        #expect(e.richMarks.isEmpty)
        #expect(e.historyJsonString(maxSteps: 32, maxBytes: 64 * 1024) == histBefore)

        // Other inline marks still apply normally on headings.
        e.toggleMark(.italic)
        #expect(e.hasRichMark(.bold))
        #expect(e.hasRichMark(.italic))
        #expect(e.richMarks == [RichMarkRange(0..<5, .italic)])

        // Turning the heading back into a Paragraph drops implicit Bold while keeping Italic.
        e.toggleBlock(.heading(1))
        #expect(e.activeBlock == .paragraph)
        #expect(!e.hasRichMark(.bold))
        #expect(e.hasRichMark(.italic))

        // Mixed selection spanning Heading + Paragraph toggles Bold on the Paragraph portion only.
        e.setCaret(0)
        e.setBlock(.heading(2))
        e.setSelection(anchor: 0, focus: e.text.utf8.count)
        #expect(!e.hasRichMark(.bold), "body line is not bold yet")
        e.toggleMark(.bold)
        #expect(e.hasRichMark(.bold))
        let bodyBold = e.richMarks.contains { m in m.mark == .bold && m.start == 6 && m.end == 10 }
        let headingBold = e.richMarks.contains { m in m.mark == .bold && m.start < 5 }
        #expect(bodyBold, "paragraph portion gained bold: \(e.richMarks)")
        #expect(!headingBold, "heading stores no redundant bold")
        e.toggleMark(.bold)
        #expect(!e.hasRichMark(.bold))
        let anyBold = e.richMarks.contains { m in m.mark == .bold }
        #expect(!anyBold)
        assertInvariants(e, "mixed")

        // When a field disallows bold, headings do not report it.
        var noBold = TextEdit("Title", multiline: true).rich().allowRichMarks(.italic)
        noBold.setBlock(.heading(1))
        #expect(!noBold.hasRichMark(.bold))
    }

    @Test("Enter in a heading starts a paragraph and Backspace at its start unwraps it")
    func headingEnterStartsParagraphAndBackspaceUnwraps() {
        var e = TextEdit("Title", multiline: true).rich()
        e.setBlock(.heading(1))
        e.setCaret(5)

        // Enter at the end of a heading starts an unbolded body Paragraph.
        let out = e.handleKey(key(.enter))
        #expect(out != .submit)
        #expect(e.text == "Title\n")
        #expect(e.blocks == [.heading(1), .paragraph])
        #expect(!e.hasRichMark(.bold))

        // Typing on the new line stays regular body text.
        _ = e.handleKey(key(.text("body")))
        #expect(e.text == "Title\nbody")
        #expect(e.richMarks.isEmpty)

        // Enter in the middle of a heading splits into Heading + Paragraph.
        var mid = TextEdit("HelloWorld", multiline: true).rich()
        mid.setBlock(.heading(2))
        mid.setCaret(5)
        _ = mid.handleKey(key(.enter))
        #expect(mid.text == "Hello\nWorld")
        #expect(mid.blocks == [.heading(2), .paragraph])

        // Enter on an empty heading resets it to Paragraph.
        var empty = TextEdit("", multiline: true).rich()
        empty.setBlock(.heading(3))
        _ = empty.handleKey(key(.enter))
        #expect(empty.text == "")
        #expect(empty.blocks == [.paragraph])

        // Shift+Enter in a rich heading inserts a soft break keeping the heading level.
        var soft = TextEdit("Line1", multiline: true).rich()
        soft.setBlock(.heading(1))
        soft.setCaret(5)
        _ = soft.handleKey(key(.enter, Mods(shift: true)))
        #expect(soft.text == "Line1\n")
        #expect(soft.blocks == [.heading(1), .heading(1)])
        #expect(soft.softBreaks == [1])
        // Backspace on the soft-broken continuation rejoins the heading line.
        _ = soft.handleKey(key(.backspace))
        #expect(soft.text == "Line1")
        #expect(soft.blocks == [.heading(1)])
        #expect(soft.softBreaks.isEmpty)

        // Backspace at the start of a heading unwraps it to Paragraph (1 undo step), and a second
        // Backspace merges it with the previous line.
        var bs = TextEdit.fromRichParts(text: "intro\nHeading", blocks: [.paragraph, .heading(1)])
        bs.setCaret(6)
        _ = bs.handleKey(key(.backspace))
        #expect(bs.text == "intro\nHeading")
        #expect(bs.blocks == [.paragraph, .paragraph])
        _ = bs.undo()
        #expect(bs.blocks == [.paragraph, .heading(1)])
        _ = bs.redo()
        _ = bs.handleKey(key(.backspace))
        #expect(bs.text == "introHeading")
        #expect(bs.blocks == [.paragraph])
    }

    @Test("allowBlocks gates headings per level and rules")
    func allowBlocksGatesHeadingsPerLevelAndRules() {
        var e = TextEdit("a\nb", multiline: true).rich()
            .allowBlocks(blocks: [.heading(1), .heading(2), .heading(3), .quote])
        #expect(e.allowsBlock(.heading(1)))
        #expect(e.allowsBlock(.heading(3)))
        #expect(!e.allowsBlock(.heading(4)))
        #expect(!e.allowsBlock(.rule))

        e.setCaret(0)
        e.toggleBlock(.heading(4))
        #expect(e.blocks[0] == .paragraph)
        e.toggleBlock(.heading(2))
        #expect(e.blocks[0] == .heading(2))
        e.insertRule()
        #expect(e.text == "a\nb", "disallowed rule is not inserted")

        // Paste downgrades disallowed H4 and Rule to Paragraph while keeping H2.
        var dest = TextEdit("", multiline: true).rich().allowBlocks(blocks: [.heading(2)])
        dest.pasteHTML("<h2>Keep</h2><h4>Drop</h4><hr><p>End</p>", plain: "Keep\nDrop\nEnd")
        #expect(dest.blocks == [.heading(2), .paragraph, .paragraph, .paragraph])

        // Excluding all headings makes toggleBlock(.heading(1)) a no-op.
        var noH = TextEdit("plain", multiline: true).rich().allowBlocks(blocks: [.quote])
        noH.toggleBlock(.heading(1))
        #expect(noH.blocks == [.paragraph])

        // The option-set spelling matches the kind-list spelling.
        #expect(Block.AllowMask(blocks: [.heading(2), .rule]) == [.paragraph, .heading2, .rule])
        #expect(Block.AllowMask.all.contains(.headings) && Block.AllowMask.all.contains(.rule))
    }

    @Test("horizontal rule insertion, caret stepping, deletion and undo")
    func horizontalRuleInsertionCaretSteppingDeletionAndUndo() {
        // Insert rule at end of line places caret on editable Paragraph after it.
        var e = TextEdit("above", multiline: true).rich()
        e.setCaret(5)
        e.insertRule()
        #expect(e.text == "above\n\n")
        #expect(e.blocks == [.paragraph, .rule, .paragraph])
        #expect(e.selectedUTF8Range == 7..<7)

        _ = e.handleKey(key(.text("below")))
        #expect(e.text == "above\n\nbelow")
        #expect(e.blocks == [.paragraph, .rule, .paragraph])

        // Caret steps over the rule with Left and Right.
        e.setCaret(5)
        _ = e.handleKey(key(.arrowRight))
        #expect(e.selectedUTF8Range == 7..<7, "Right steps over rule to start of 'below'")
        _ = e.handleKey(key(.arrowLeft))
        #expect(e.selectedUTF8Range == 5..<5, "Left steps over rule to end of 'above'")

        // setCaret landing on the rule snaps off it.
        e.setCaret(6)
        #expect(e.selectedUTF8Range != 6..<6)

        // Shift+Right from the end of 'above' extends over the rule.
        e.setCaret(5)
        _ = e.handleKey(key(.arrowRight, Mods(shift: true)))
        #expect(e.anchor == 5 && e.cursor == 7)

        // Backspace at start of 'below' deletes the rule in one step, and undo restores it.
        e.setCaret(7)
        _ = e.handleKey(key(.backspace))
        #expect(e.text == "above\nbelow")
        #expect(e.blocks == [.paragraph, .paragraph])
        #expect(e.selectedUTF8Range == 6..<6)
        _ = e.undo()
        #expect(e.text == "above\n\nbelow")
        #expect(e.blocks == [.paragraph, .rule, .paragraph])

        // Forward Delete at end of 'above' deletes the rule in one step.
        e.setCaret(5)
        _ = e.handleKey(key(.delete))
        #expect(e.text == "above\nbelow")
        #expect(e.blocks == [.paragraph, .paragraph])
        _ = e.undo()
        #expect(e.blocks == [.paragraph, .rule, .paragraph])

        // Right / Down before a trailing rule adds an editable Paragraph after it (undoable).
        var trailing = TextEdit.fromRichParts(text: "top\n", blocks: [.paragraph, .rule])
        #expect(trailing.selectedUTF8Range == 3..<3, "initial caret snaps off trailing rule")
        _ = trailing.handleKey(key(.arrowRight))
        #expect(trailing.text == "top\n\n")
        #expect(trailing.blocks == [.paragraph, .rule, .paragraph])
        #expect(trailing.selectedUTF8Range == 5..<5)
        _ = trailing.undo()
        #expect(trailing.text == "top\n")
        #expect(trailing.blocks == [.paragraph, .rule])

        // Insert rule on empty document creates [Rule, Paragraph] with caret on Paragraph.
        var empty = TextEdit("", multiline: true).rich()
        empty.insertRule()
        #expect(empty.text == "\n")
        #expect(empty.blocks == [.rule, .paragraph])
        #expect(empty.selectedUTF8Range == 1..<1)
        _ = empty.undo()
        #expect(empty.text == "")
        #expect(empty.blocks == [.paragraph])

        // Insert rule at the start of a non-empty line puts the rule above it.
        var start = TextEdit("line", multiline: true).rich()
        start.setCaret(0)
        start.insertRule()
        #expect(start.text == "\nline")
        #expect(start.blocks == [.rule, .paragraph])
        #expect(start.selectedUTF8Range == 1..<1)

        // toggleBlock(.rule) on non-empty text preserves the text by inserting a rule.
        var tb = TextEdit("keep", multiline: true).rich()
        tb.setCaret(4)
        tb.toggleBlock(.rule)
        #expect(tb.text == "keep\n\n")
        #expect(tb.blocks == [.paragraph, .rule, .paragraph])

        // setBlock(.rule) on an empty middle line turns it into a rule and steps the caret forward.
        var mid = TextEdit("a\n\nb", multiline: true).rich()
        mid.setCaret(2)
        mid.setBlock(.rule)
        #expect(mid.blocks == [.paragraph, .rule, .paragraph])
        #expect(mid.selectedUTF8Range == 3..<3)

        // Non-empty Rule line passed via fromRichParts is demoted to Paragraph.
        let bad = TextEdit.fromRichParts(text: "not empty", blocks: [.rule])
        #expect(bad.blocks == [.paragraph])

        // Enter after a rule line always starts a paragraph; soft breaks never touch a rule.
        var sb = TextEdit.fromRichParts(text: "a\n\nb", blocks: [.paragraph, .rule, .paragraph], softBreaks: [1, 2])
        #expect(sb.softBreaks.isEmpty)
        sb.setCaret(1)
        _ = sb.handleKey(key(.enter, Mods(shift: true)))
        assertInvariants(sb, "shift-enter near rule")
    }

    @Test("HTML round-trip and history JSON for headings and rules")
    func htmlRoundTripAndHistoryJSONForHeadingsAndRules() {
        let html = "<h1>One</h1><h2>Two <em>em</em></h2><h3>Three</h3><h4>Four</h4><h5>Five</h5><h6>Six</h6><hr><p>Body</p><hr>"
        let e = TextEdit.fromHTML(html)
        #expect(e.text == "One\nTwo em\nThree\nFour\nFive\nSix\n\nBody\n")
        #expect(e.blocks == [
            .heading(1), .heading(2), .heading(3), .heading(4), .heading(5), .heading(6),
            .rule, .paragraph, .rule,
        ])
        #expect(e.richMarks == [RichMarkRange(8..<10, .italic)])
        #expect(e.toHTML() == html)

        // Leading and consecutive <hr> round-trip cleanly.
        let hrs = TextEdit.fromHTML("<hr><hr><p>after</p>")
        #expect(hrs.text == "\n\nafter")
        #expect(hrs.blocks == [.rule, .rule, .paragraph])
        #expect(hrs.toHTML() == "<hr><hr><p>after</p>")

        // Standalone <hr> round-trips cleanly.
        let solo = TextEdit.fromHTML("<hr>")
        #expect(solo.text == "")
        #expect(solo.blocks == [.rule])
        #expect(solo.toHTML() == "<hr>")

        // <h1>..<h6> no longer add a stored bold mark; <pre> keeps code.
        let pre = TextEdit.fromHTML("<pre><h2>x</h2></pre>")
        #expect(pre.blocks.allSatisfy { $0 == .code })
        #expect(TextEdit.fromHTML("<h3><b>B</b> t</h3>").richMarks.isEmpty)

        // History JSON preserves Heading levels and Rule across undo/redo.
        var h = TextEdit("Title", multiline: true).rich()
        h.setBlock(.heading(2))
        h.setCaret(5)
        h.insertRule()
        let json = h.historyJsonString(maxSteps: 32, maxBytes: 64 * 1024)
        #expect(json != nil)
        var loaded = TextEdit.fromRichParts(text: h.text, richMarks: h.richMarks, blocks: h.blocks)
        let restoredOK = loaded.restoreHistoryJson(json ?? "")
        #expect(restoredOK)
        _ = loaded.undo()
        #expect(loaded.text == "Title")
        #expect(loaded.blocks == [.heading(2)])
        _ = loaded.redo()
        #expect(loaded.text == "Title\n\n")
        #expect(loaded.blocks == [.heading(2), .rule, .paragraph])
    }

    @Test("rich display specs style headings with size and bold under inline marks and IME")
    func richDisplaySpecsStylesHeadings() {
        var base = TextStyle()
        base.size = 14
        base.weight = 400
        var e = TextEdit.fromHTML("<h1>Big <em>it</em></h1><hr><p>Body</p>")
        let specs = e.richDisplaySpecs(baseStyle: base, style: RichStyle())
        #expect(specs.blocks == [.heading(1), .rule, .paragraph])
        let h1Size = Block.heading(1).headingSize(baseSize: 14)
        // The block span comes first so inline marks layer on top.
        #expect(specs.spans.first?.byteRange == 0..<6)
        #expect(specs.spans.first?.size == h1Size)
        #expect(specs.spans.first?.weight == 650)
        let flat = RichSpanFlattener.flatten(specs.spans, in: specs.displayText, base: base)
        let big = flat.first { $0.text == "Big " }
        let it = flat.first { $0.text == "it" }
        #expect(big?.size == h1Size && big?.weight == 650 && big?.italic == false)
        #expect(it?.size == h1Size && it?.weight == 650 && it?.italic == true)
        let bodySized = flat.contains { (s: TextSpan) -> Bool in s.text.contains("Body") && s.size == h1Size }
        #expect(!bodySized)

        // Active IME preedit inside a heading keeps the heading's size and bold weight.
        e.setCaret(3)
        e.setPreedit("日")
        let ime = e.richDisplaySpecs(baseStyle: base, style: RichStyle())
        #expect(ime.blocks == [.heading(1), .rule, .paragraph])
        let imeHit = ime.spans.contains { (s: RichSpan) -> Bool in
            s.byteRange.lowerBound <= 3 && s.byteRange.upperBound >= 6 && s.size == h1Size && s.weight == 650
        }
        #expect(imeHit)
    }

    @Test("random edits keep heading/rule invariants")
    func randomEditsKeepHeadingRuleInvariants() {
        var seed: UInt64 = 0x3A14_6C00
        func next(_ n: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(n))
        }
        var e = TextEdit("Hello\nworld\n\nend", multiline: true).rich()
        for step in 0..<400 {
            let len = e.text.utf8.count
            switch next(9) {
            case 0: e.setCaret(next(len + 1))
            case 1: e.setSelection(anchor: next(len + 1), focus: next(len + 1))
            case 2: _ = e.handleKey(key(.text(["a", "é", " ", "x"][next(4)])))
            case 3: _ = e.handleKey(key(.enter, Mods(shift: next(2) == 0)))
            case 4: _ = e.handleKey(key([.backspace, .delete, .arrowLeft, .arrowRight][next(4)]))
            case 5:
                let l = UInt8(next(8))
                e.setBlock([.paragraph, .bullet(l), .numbered(l), .quote, .code, .heading(l), .rule][next(7)])
            case 6: e.toggleMark([.bold, .italic, .code][next(3)])
            case 7: e.insertRule()
            default: _ = next(2) == 0 ? e.undo() : e.redo()
            }
            assertInvariants(e, "step \(step)")
        }
    }

    @Test("a11y groups heading line runs under one heading wrapper per paragraph")
    func a11yHeadingGrouping() {
        // `rich_headings_expose_heading_role_level_and_selection_in_accesskit`: H1, body, H3.
        let content = "Main Title\nBody text\nSubheading"
        let starts = [0, 11, 21]
        let texts = ["Main Title\n", "Body text\n", "Subheading"]
        let groups = RichHeadingA11y.group(content: content, lineStarts: starts, lineTexts: texts,
                                           blocks: [.heading(1), .paragraph, .heading(3)], softBreaks: [])
        #expect(groups == [
            .init(level: 1, lines: [0], label: "Main Title"),
            .init(level: nil, lines: [1], label: ""),
            .init(level: 3, lines: [2], label: "Subheading"),
        ])

        // `rich_wrapped_heading_groups_all_visual_runs_under_one_heading_node`: one wrapped H1
        // paragraph spanning three visual lines is one wrapper.
        let wrapped = RichHeadingA11y.group(content: "one two three\nbody", lineStarts: [0, 4, 8, 14],
                                            lineTexts: ["one ", "two ", "three\n", "body"],
                                            blocks: [.heading(1), .paragraph], softBreaks: [])
        #expect(wrapped.count == 2)
        #expect(wrapped.first == .init(level: 1, lines: [0, 1, 2], label: "one two three"))

        // A soft-broken continuation of the same level joins; a different level does not.
        let soft = RichHeadingA11y.group(content: "a\nb\nc", lineStarts: [0, 2, 4], lineTexts: ["a\n", "b\n", "c"],
                                         blocks: [.heading(2), .heading(2), .heading(1)], softBreaks: [1, 2])
        #expect(soft.map(\.level) == [2, 1])
        #expect(soft.map(\.lines) == [[0, 1], [2]])

        // No headings: one plain run per line.
        let plain = RichHeadingA11y.group(content: "x\ny", lineStarts: [0, 2], lineTexts: ["x\n", "y"],
                                          blocks: [.paragraph, .rule], softBreaks: [])
        #expect(plain.allSatisfy { $0.level == nil } && plain.count == 2)
    }

    @MainActor
    @Test("a rule line paints a hairline in the quote-bar colour")
    func ruleLinePaintsHairline() {
        let edit = TextEdit.fromRichParts(text: "a\n\nb", blocks: [.paragraph, .rule, .paragraph])
        let style = RichStyle()
        let system = TextSystem()
        var font = TextStyle()
        font.size = 14
        let shaped = system.shape(text: edit.text, style: font, maxWidth: 200, pixelScale: 1)
        var rects: [(SIMD4<Float>, Float, Color)] = []
        RichTextFieldRender.emitBlockDecorations(
            blocks: edit.blocks, softBreaks: edit.softBreaks, richStyle: style,
            displayText: edit.text, shaped: shaped, textSystem: system, font: font,
            textColor: .srgb(0, 0, 0), innerW: 200, textOriginX: 0, textOriginY: 0,
            scaleVec: Vec2(1, 1), pxScale: 1, shapingScale: 1,
            rect: { rects.append(($0, $1, $2)) }, glyph: { _, _, _ in })
        #expect(rects.count == 1)
        if let r = rects.first {
            #expect(r.0.w == 1 && r.0.z >= 200)
            #expect(r.2 == style.quoteBar)
        }
    }
}
