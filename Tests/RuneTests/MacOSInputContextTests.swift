import Testing
@testable import Rune

@Suite("AppKit text-input context lifetime")
struct MacOSInputContextTests {
    @Test func orderingAWindowDoesNotMaterializeTextInput() {
        var context = MacOSLazyInputContext()
        #expect(!context.created)
        #expect(!context.shouldExpose(marked: false))
        #expect(context.setAllowed(false, activeFirstResponder: true) == .none)
        #expect(context.setAllowed(true, activeFirstResponder: false) == .none)
        #expect(context.shouldExpose(marked: false))
        #expect(!context.created)
        #expect(context.setAllowed(false, activeFirstResponder: false) == .none)
    }

    @Test func aKeyEditorActivatesOnlyOnTransitionAndDiscardsOnlyItsOwnContext() {
        var context = MacOSLazyInputContext()
        #expect(context.setAllowed(true, activeFirstResponder: true) == .activate)
        context.didCreate()
        #expect(context.created)
        #expect(context.setAllowed(true, activeFirstResponder: true) == .none)
        #expect(context.setAllowed(false, activeFirstResponder: true) == .deactivateIfCurrent)
        #expect(context.shouldExpose(marked: true))
        #expect(!context.shouldExpose(marked: false))
        #expect(context.setAllowed(false, activeFirstResponder: false) == .none)
        #expect(context.setAllowed(true, activeFirstResponder: true) == .activate)
        #expect(context.setAllowed(false, activeFirstResponder: false) == .deactivateIfCurrent)
    }
}
