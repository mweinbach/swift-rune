#if DEBUG
import Testing
@testable import Rune

@Suite("Spelling ranges in the memo verifier")
struct SpellMemoIdentityTests {
    @Test func allocatingOptionalStorageAloneDoesNotChangeSpelling() {
        let fresh: El<Void> = col()
        var stored = fresh
        _ = stored.ensureCold()
        #expect(fresh._cold == nil)
        #expect(stored._cold != nil)
        #expect(MemoDifference.first(stored, fresh, state: nil) == nil)
        #expect(MemoDifference.first(fresh, stored, state: nil) == nil)
    }

    @Test func explicitExclusionsRemainObservable() {
        struct State { var edit = TextEdit("one two") }
        let field = textInput(key: "field", \State.edit).spellcheck()
        let first = field.spellcheckSkipRange(0..<3)
        let second = field.spellcheckSkipRange(4..<7)
        #expect(MemoDifference.first(field, first, state: State())?.kind == "a11y")
        #expect(MemoDifference.first(first, second, state: State())?.kind == "a11y")
        #expect(MemoDifference.first(first, first, state: State()) == nil)
    }
}
#endif
