import Foundation
import Testing
@testable import RuneCLI

@Suite("Development reload decisions")
struct DevChangeTests {
    private func decide(_ before: [String: String], _ after: [String: String],
                        kind: ProjectToolchain = .cargo, patterns: [String] = ["src/**/*.rs"],
                        validate: ((String, Data) throws -> Void)? = nil) -> DevChange? {
        DevChange.classify(crateKey: "app/", patterns: patterns, kind: kind,
                           before: before.mapValues { Data($0.utf8) }, after: after.mapValues { Data($0.utf8) },
                           validate: validate)
    }

    @Test func sortedChangeListsAndNonSourceEditsRestart() {
        let base = ["app/src/view.rs": "fn view() {}", "app/src/theme.rs": "fn theme() {}", "app/app.txt": "a"]
        #expect(decide(base, base) == nil)
        var edit = base
        edit["app/src/view.rs"] = nil
        edit["app/src/new.rs"] = "fn new() {}"
        #expect(decide(base, edit) == .restart(reason: "files added/removed: app/src/new.rs, app/src/view.rs"))
        edit = base
        edit["app/src/theme.rs"] = "fn theme() { f(); }"
        edit["app/src/view.rs"] = "fn view() { g(); }"
        #expect(decide(base, edit) == .patch(files: ["app/src/theme.rs", "app/src/view.rs"]))
        #expect(decide(base, edit, patterns: ["src/view.rs"]) == .restart(reason: "outside --patch globs: app/src/theme.rs"))
        edit["app/app.txt"] = "b"
        #expect(decide(base, edit, patterns: ["**"]) == .restart(reason: "outside --patch globs: app/app.txt"))
        let external = "app-extra/src/view.rs"
        #expect(decide([external: ""], [external: "fn new() {}"]) == .restart(reason: "outside --patch globs: \(external)"))
        let file = "app/src/view.rs"
        let nonText = DevChange.classify(crateKey: "app", patterns: ["**"], kind: .cargo, before: [file: Data()],
                                         after: [file: Data([0xff])])
        #expect(nonText == .restart(reason: "non-UTF-8 edit in \(file)"))
    }

    @Test func incompleteSaveTakesPriorityOverContractChanges() {
        let a = "app/src/a.rs", b = "app/src/b.rs"
        let base = [a: "struct State { n: u32 }", b: "fn view() {}"]
        let edit = [a: "struct State { n: u64 }", b: "fn view( {"]
        guard case .waitForSyntax(let file, let error) = decide(base, edit) else {
            Issue.record("An incomplete file must freeze the generation")
            return
        }
        #expect(file == b)
        #expect(!error.isEmpty)
        let complete = [a: "struct State { n: u64 }", b: "fn view() { a(); }"]
        guard case .restart(let reason) = decide(base, complete) else {
            Issue.record("Changing model storage requires an app restart")
            return
        }
        #expect(reason.hasPrefix(a))
        let validated = decide(base, complete) { file, _ in
            if file == b { throw CLIError("bad source") }
        }
        guard case .waitForSyntax(let invalid, _) = validated else {
            Issue.record("Source validator error was ignored")
            return
        }
        #expect(invalid == b)
    }

    @Test func layoutRelevantCrossFileConstantsUseTheWholeSnapshot() {
        let theme = "app/src/theme.rs", model = "app/src/model.rs", view = "app/src/view.rs"
        let base = [theme: "pub const ACTIVE: u32 = 1; pub const WIDTH: usize = 4;",
                    model: "struct State { p: [u8; crate::theme::WIDTH] }",
                    view: "fn view() -> u32 { crate::theme::ACTIVE }"]
        var changed = base
        changed[theme] = "pub const ACTIVE: u32 = 3; pub const WIDTH: usize = 4;"
        changed[view] = "fn view() -> u32 { crate::theme::ACTIVE + 1 }"
        #expect(decide(base, changed) == .patch(files: [theme, view]))
        changed[theme] = "pub const ACTIVE: u32 = 3; pub const WIDTH: usize = 8;"
        guard case .restart(let reason) = decide(base, changed) else {
            Issue.record("A const used in another file's array length requires a restart")
            return
        }
        #expect(reason.hasPrefix(theme))
    }

    @Test func swiftFunctionBodiesAllowLocalEditsButKeepStorageSignaturesAndFactories() {
        let key = "app/Sources/App/View.swift"
        let base = """
        import Rune
        struct State: Codable { var counter: Int = 1 }
        @MainActor func view(_ state: State) -> String {
            return "hello"
        }
        func makePlugin() -> String { "factory" }
        """
        func change(_ from: String, _ to: String) -> DevChange? {
            decide([key: base], [key: base.replacingOccurrences(of: from, with: to)], kind: .swift, patterns: ["Sources/**/*.swift"])
        }
        #expect(change("hello", "goodbye") == .patch(files: [key]))
        #expect(change("return", "/* } */ return") == .patch(files: [key]))
        for edit in [("Int", "Double"), ("_ state", "value state"), ("factory", "new"),
                     ("return", "struct Local { var fields: Bool }; return"),
                     ("return", "func nested() {}; return"), ("return", "#custom(3); return")] {
            guard case .restart = change(edit.0, edit.1) else {
                Issue.record("Unsafe edit \(edit.0) → \(edit.1) allowed")
                continue
            }
        }
        guard case .waitForSyntax = change("return", "if true { return") else {
            Issue.record("A partial Swift save must wait")
            return
        }
    }
}
