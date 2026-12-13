import Testing
@testable import Rune

@Suite("Typed substitutions and the editor undo stack")
struct TextSubstitutionTests {
    private func type(_ string: String, into edit: inout TextEdit) {
        for scalar in string.unicodeScalars {
            _ = edit.handleKey(.init(key: .text(String(scalar))))
        }
    }

    @Test func defaultsAndContext() {
        var edit = TextEdit()
        let sample = "\"hello\" don't -- --- omw "
        #expect(edit.substitutions() == .none)
        type(sample, into: &edit)
        #expect(edit.text == sample)

        var quotes = TextEdit().withSubstitutions(.none.withSmartQuotes(true))
        type("He said, \"I don't think 'yes' works\" (\"ok\"). \"'nested'\"", into: &quotes)
        #expect(quotes.text == "He said, “I don’t think ‘yes’ works” (“ok”). “‘nested’”")
        var german = TextEdit().withSubstitutions(.prose)
        german.setQuoteStyle(.fromQuad(["„", "“", "‚", "‘"]))
        type("\"Hallo\" 'Welt'", into: &german)
        #expect(german.text == "„Hallo“ ‚Welt‘")
        let fallback = QuoteStyle.fromQuad(["", "»", "", ""])
        #expect(fallback == .init(doubleClose: "»"))
    }

    @Test func undoOnlyRevertsTheReplacement() {
        var edit = TextEdit("hello ").withSubstitutions(.all)
        type("\"", into: &edit)
        #expect(edit.text == "hello “")
        #expect(edit.undo() == true)
        #expect(edit.text == "hello \"" && edit.cursor == 7)
        #expect(edit.redo() == true)
        #expect(edit.text == "hello “")
        var contraction = TextEdit().withSubstitutions(.prose)
        type("don'", into: &contraction)
        #expect(contraction.text == "don’")
        #expect(contraction.undo() == true)
        #expect(contraction.text == "don'")
    }

    @Test func smartDashBothPaths() {
        var edit = TextEdit().withSubstitutions(.none.withSmartDashes(true))
        type("a--", into: &edit)
        #expect(edit.text == "a–")
        #expect(edit.undo() == true)
        #expect(edit.text == "a--" && edit.cursor == 3)
        type("-", into: &edit)
        #expect(edit.text == "a—")
        #expect(edit.undo() == true)
        #expect(edit.text == "a---")
        var direct = TextEdit().withSubstitutions(.prose)
        type("wait----", into: &direct)
        #expect(direct.text == "wait—-")
    }

    @Test func shortcutBoundariesAndAtomicQuotes() {
        let base = TextEdit().withSubstitutions(.prose)
            .withTextReplacements([.init("omw", "On my way!"), .init("(c)", "©"),
                                   .init("omw", "later"), .init("e\u{301}", "decomposed")])
        var edit = base
        type("bomw omw ", into: &edit)
        #expect(edit.text == "bomw On my way! " && edit.cursor == edit.text.utf8.count)
        #expect(edit.undo() == true)
        #expect(edit.text == "bomw omw " && edit.cursor == 9)
        var punct = base
        type("(c) omw.", into: &punct)
        #expect(punct.text == "© On my way!.")
        #expect(punct.undo() == true)
        #expect(punct.text == "© omw.")
        var combined = base
        type("é e\u{301} omw\"", into: &combined)
        #expect(combined.text == "é decomposed On my way!”")
        #expect(combined.undo() == true)
        #expect(combined.text == "é decomposed omw\"")
        var multi = base.withReturnInsertsNewline()
        multi.multiline = true
        type("omw", into: &multi)
        _ = multi.handleKey(.init(key: .enter))
        #expect(multi.text == "On my way!\n" && multi.cursor == multi.text.utf8.count)
        #expect(multi.undo() == true)
        #expect(multi.text == "omw\n" && multi.cursor == 4)
    }

    @Test func secureCodeAndPasteSkipSubstitutionAndBudgetsNeverPartiallyExpand() {
        let base = TextEdit().withSubstitutions(.prose).withTextReplacements([.init("omw", "On my way!")])
        let original = "\"omw\" -- "
        var secret = base
        secret.isSecure = true
        type(original, into: &secret)
        #expect(secret.text == original)
        var code = base.rich()
        code.setBlock(.code)
        type(original, into: &code)
        #expect(code.text == original)
        var pasted = base
        pasted.paste(original)
        #expect(pasted.text == original)
        var bulk = base
        _ = bulk.handleKey(.init(key: .text(original)))
        #expect(bulk.text == original)
        var budget = base.withInputBudget(.chars(5))
        type("omw ", into: &budget)
        #expect(budget.text == "omw ")
        var bounded = base.withInputBudget(.chars(3))
        type("omw ", into: &bounded)
        #expect(bounded.text == "omw")
    }
}
