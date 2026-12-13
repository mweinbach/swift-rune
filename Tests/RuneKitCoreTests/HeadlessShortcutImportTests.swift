import Testing
import RuneHeadless

@Suite struct HeadlessShortcutImportTests {
    struct App {
        var input = ShortcutRecorderState()
    }

    @Test func buildersAndManualValidation() {
        var app = App()
        app.input.begin()
        let next = ShortcutChord(key: "a", modifiers: .control)
        app.input.finishValidation(next, result: .failure(.message("Reserved")))
        #expect(app.input.error == nil && app.input.rejection == .message("Reserved"))
        #expect(shortcutRejectionMessage(.message("Reserved"), next) == "Reserved")
        #expect(DEFAULT_PLACEHOLDER == "Record shortcut")
        let path: ShortcutAccess<App> = \.input
        #expect(app[keyPath: path].refused == next)
        let change = ShortcutChangeHandler { (_: inout App, _, _) in .success(()) }
        #expect(change.ptrEq(change))
    }
}
