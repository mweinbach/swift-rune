import Testing
@testable import Rune

@Suite("Spelling cache dependencies")
struct SpellRevisionTests {
    @Test func activePauseIsKeyedByCaretAndByteExactPath() {
        var watch = SpellPauseWatch(path: "é")
        #expect(SpellPause.stateSig(nil) == 0)
        #expect(SpellPause.stateSig(watch) == 0)
        _ = watch.observe(path: "é", text: "hi", caret: 2, now: 0)
        let first = SpellPause.stateSig(watch)
        #expect(first != 0)
        #expect(SpellPause.waitingFor(watch, path: "é", range: 0..<0) == 2)
        #expect(SpellPause.waitingFor(watch, path: "é", range: 1..<2) == nil)
        #expect(SpellPause.waitingFor(watch, path: "e\u{301}", range: 0..<0) == nil)
        var alternate = watch
        alternate.path = "e\u{301}"
        #expect(SpellPause.stateSig(alternate) != first)
        _ = watch.observe(path: "é", text: "hi!", caret: 3, now: 0.1)
        #expect(SpellPause.stateSig(watch) != first)
        _ = watch.tick(now: 10)
        #expect(SpellPause.stateSig(watch) == 0)
    }

    @Test func scopedOverridesAvoidChangesToTheBackend() {
        let backing = AndroidSpellChecker { _, _, _ in true }
        let checker = SpellChecker(backend: backing)
        let learned = Spell.threadLearnCount()
        let initial = Spell.revision()
        Spell.withTestMisspelled({ _ in [0..<2] }) {
            #expect(Spell.revision() != initial)
            #expect(checker.misspelledUTF8Ranges(in: "hi") == [0..<2])
            Spell.withTestMisspelled({ _ in [] }) {
                #expect(checker.misspelledUTF8Ranges(in: "hi").isEmpty)
            }
            #expect(checker.misspelledUTF8Ranges(in: "hi") == [0..<2])
            checker.learnWord("hi")
        }
        #expect(Spell.threadLearnCount() == learned + 1)
        #expect(Spell.revision() != initial)
        let wake = SpellArrival()
        #expect(checker.misspelledUTF8Ranges(in: "hi", wake: wake).isEmpty)
        #expect(backing.deliver(1, spans: [.init(offsetUTF16: 0, lengthUTF16: 2)]))
        #expect(checker.misspelledUTF8Ranges(in: "hi") == [0..<2])
    }
}
