import Testing
@testable import Rune

@Suite("System text substitutions")
struct SpellSubstitutionTests {
    @Test func defaultsOverrideCheckerAndSuppressDisabledDuplicates() {
        let entries: [Any] = [
            ["replace": "omw", "with": "On my way!", "on": true],
            ["replace": "brb", "with": "Be right back", "on": false],
            ["replace": "", "with": "ignored"], ["replace": "same", "with": "same"],
            ["replace": "omw", "with": "Duplicate"], ["replace": "erase", "with": ""],
            ["replace": "skip", "on": 42], ["replace": 13, "with": "ignored"], "invalid"
        ]
        let merged = Spell.mergeReplacementPairs(defaults: entries,
            checker: [.init("omw", "Older value"), .init("brb", "Stale enabled"),
                      .init("ty", "Thank you!"), .init("noop", "noop")])
        #expect(merged == [.init("omw", "On my way!"), .init("erase", ""), .init("ty", "Thank you!")])
    }

    @Test func suppressionHonorsSystemStringFlagsAndUtf8Identity() {
        let off: [Any] = [false, 0, "0", "NO", "no", "false", "FALSE"]
        let defaults: [Any] = off.enumerated().map { index, flag in
            ["replace": "key-\(index)", "with": "hidden", "on": flag] as [String: Any]
        }
        let checker = off.indices.map { UserTextReplacement("key-\($0)", "cached") }
            + [.init("é", "one"), .init("e\u{301}", "two")]
        let pairs = Spell.mergeReplacementPairs(defaults: defaults, checker: checker)
        #expect(pairs.map(\.with) == ["one", "two"])
        #expect(pairs.map { $0.replace.utf8.count } == [2, 3])
    }

    @Test func nestedOverridesRestoreOnReturnAndThrow() {
        enum Early: Error { case done }
        let baseline = Spell.systemSubstitutionPrefs()
        let prefs = SystemSubstitutionPrefs(smartQuotes: true, smartDashes: true, textReplacement: true)
        let french = QuoteStyle.fromQuad(["«", "»", "‹", "›"])
        let before = Spell.userQuotes("fr")
        let replacements = [UserTextReplacement("omw", "On my way!")]
        Spell.withTestSubstitutionPrefs(prefs) {
            #expect(Spell.systemSubstitutionPrefs() == prefs)
            Spell.withTestQuotes(french) {
                #expect(Spell.userQuotes("fr") == french)
                Spell.withTestReplacements(replacements) {
                    Spell.refreshUserReplacements()
                    #expect(Spell.userReplacements() == replacements)
                    #expect(throws: Early.self) {
                        try Spell.withTestReplacements([]) {
                            #expect(Spell.userReplacements().isEmpty)
                            throw Early.done
                        }
                    }
                    #expect(Spell.userReplacements() == replacements)
                }
            }
            #expect(Spell.userQuotes("fr") == before)
        }
        #expect(Spell.systemSubstitutionPrefs() == baseline)
        #if !os(macOS)
        #expect(before == nil)
        #expect(Spell.userReplacements().isEmpty)
        #expect(baseline == SystemSubstitutionPrefs())
        #endif
    }
}
