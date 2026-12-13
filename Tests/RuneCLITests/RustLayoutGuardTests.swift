import Foundation
import Testing
@testable import RuneCLI

@Suite("Rust development reload contracts")
struct RustLayoutGuardTests {
    private func compare(_ base: String, edits: [(String, String)], expecting: RustLayoutGuard.Outcome) {
        for (from, to) in edits {
            let edit = base.replacingOccurrences(of: from, with: to)
            #expect(base != edit)
            #expect(RustLayoutGuard.check(base, edit) == expecting, "\(from) → \(to) in \(base)")
        }
    }

    @Test func viewAndSetupBodiesAreReloadableButLayoutsAndStartupCodeAreFixed() {
        let app = """
        const ACCENT: &str = "#1264A3";
        struct S { a: u32, b: u32 }
        fn view(s: &S) -> u32 { s.a + 1 }
        fn setup(s: &mut S) { s.a = 14; let _ = ACCENT; }
        fn main() { let s = S { a: 1, b: 2 }; app::run(s, setup, view); }
        """
        compare(app, edits: [("s.a + 1", "s.b + 20"), ("s.a = 14", "s.a = 16"), ("#1264A3", "#E04F5F")],
                expecting: .compatible)
        compare(app, edits: [
            ("a: u32, b: u32", "b: u32, a: u32"), ("s: &S", "s: &mut S"), ("a: 1", "a: 9"),
            ("s.a + 1", "static X: u32 = 3; s.a + X"), ("s.a + 1", "mystery!(s)"),
            ("s.a + 1", "struct Local { x: u32 } s.a + 1"),
        ], expecting: .restartNeeded)
        let nested = "fn view() { struct S { x: u32 } } impl T for S { fn init() -> u32 { 1 } }"
        compare(nested, edits: [("x: u32", "x: f32"), ("{ 1 }", "{ 2 }")], expecting: .restartNeeded)
        guard case .syntaxError = RustLayoutGuard.check(app, "fn view( {") else {
            Issue.record("an incomplete save should wait for syntax")
            return
        }
    }

    @Test func methodNamedMainIsDistinctFromTheEntrypointAndTraitsKeepBodies() {
        let app = """
        struct Layout;
        impl Layout {
            const N: usize = 1;
            fn main(&self) -> &'static str { "Home" }
        }
        struct Buf([u8; Layout::N]);
        struct App; impl App { fn main() -> u32 { 1 } }
        fn main() { let x = 1; }
        """
        compare(app, edits: [("\"Home\"", "\"Start\""), ("{ 1 }", "{ 2 }")], expecting: .compatible)
        compare(app, edits: [
            ("&self", "&mut self"), ("impl Layout", "impl<X> Layout"), ("N: usize = 1", "N: usize = 2"),
            ("\"Home\"", "{ static X: &str = \"Start\"; X }"), ("let x = 1;", "let x = 2;"),
        ], expecting: .restartNeeded)
        for name in ["main", "n"] {
            for item in [
                "impl S { const fn \(name)() -> usize { 1 } }",
                "impl S { #[persistent] fn \(name)(&self) -> usize { 1 } }",
                "#[persistent] impl S { fn \(name)(&self) -> usize { 1 } }",
                "impl T for S { fn \(name)(&self) -> usize { 1 } }",
            ] {
                compare(item, edits: [("{ 1 }", "{ 2 }")], expecting: .restartNeeded)
            }
        }
        compare("impl T for S { const PAD: f32 = 12.0; }", edits: [("12.0", "16.0")], expecting: .restartNeeded)
        for layout in ["struct S { buf: [u8; cap()] }", "const N: usize = cap(); struct S { buf: [u8; N] }"] {
            compare("const fn cap() -> usize { 8 } \(layout) fn view() {}", edits: [("{ 8 }", "{ 16 }")],
                    expecting: .restartNeeded)
        }
    }

    @Test func attributesAndMacroArgumentsCannotHidePersistentItems() {
        for attribute in ["#[persistent]", "#[some::macro_attr]", "#[cfg_attr(feature = \"x\", persistent)]"] {
            compare("\(attribute) fn view() { let n = 1; }", edits: [("n = 1", "n = 2")], expecting: .restartNeeded)
        }
        let inert = "#[doc = \"view\"] #[inline(never)] #[cold] #[allow(unused)] fn view() { let n = 1; }"
        compare(inert, edits: [("n = 1", "n = 2")], expecting: .compatible)
        compare(inert, edits: [("inline(never)", "inline(always)")], expecting: .restartNeeded)
        for body in ["vec![{ static X: u32 = 1; X }]", "format!(\"{}\", { struct S { x: u32 } 1 })"] {
            compare("fn view() { \(body); }", edits: [("u32", "f32")], expecting: .restartNeeded)
        }
        compare("fn view() { vec![unknown!(1)]; }", edits: [("!(1)", "!(2)")], expecting: .restartNeeded)
        compare("fn view() { vec![1, 2]; }", edits: [("1, 2", "3; 4")], expecting: .compatible)
    }

    @Test func scalarAndConstructorValueEditsKeepLayout() {
        let edits = [
            ("pub const PAD: f32 = 12.0;",
             "pub const PAD: f32 = 16.0;"),
            ("pub const OFFSET: f32 = 12.0;",
             "pub const OFFSET: f32 = -8.5;"),
            ("pub const ACCENT: &str = \"#1264A3\";",
             "pub const ACCENT: &str = \"#E04F5F\";"),
            ("pub const TITLE: &'static str = \"Inbox\";",
             "pub const TITLE: &'static str = \"Home\";"),
            ("pub const BG: [f32; 4] = [0.1, 0.2, 0.3, 1.0];",
             "pub const BG: [f32; 4] = [0.9, 0.8, 0.7, 1.0];"),
            ("pub const RGBA: [u8; 4] = [18, 100, 163, 255];",
             "pub const RGBA: [u8; 4] = [255, 0, 128, 255];"),
            ("pub const TABS: [&str; 3] = [\"A\", \"B\", \"C\"];",
             "pub const TABS: [&str; 3] = [\"X\", \"Y\", \"Z\"];"),
            ("pub const TAGS: &[&str] = &[\"a\", \"b\"];",
             "pub const TAGS: &[&str] = &[\"a\", \"b\", \"c\"];"),
            ("pub const SIZE: (f32, f32) = (800.0, 600.0);",
             "pub const SIZE: (f32, f32) = (1024.0, 720.0);"),
            ("const COLS: usize = 3; fn view() -> usize { COLS }",
             "const COLS: usize = 4; fn view() -> usize { COLS }"),
            ("const LIMIT: u32 = 10; fn view() -> u32 { LIMIT }",
             "const LIMIT: u32 = 25; fn view() -> u32 { LIMIT }"),
            ("const ENABLED: bool = true; fn view() -> bool { ENABLED }",
             "const ENABLED: bool = false; fn view() -> bool { ENABLED }"),
            ("pub const ACCENT: Color = Color::hex(0x1264A3);",
             "pub const ACCENT: Color = Color::hex(0xFF5500);"),
            ("pub const RED: Color = Color { r: 0.92, g: 0.34, b: 0.34, a: 1.0 };",
             "pub const RED: Color = Color { r: 0.20, g: 0.80, b: 0.40, a: 1.0 };"),
            ("const STYLE: TextStyle = TextStyle::new(15.0, 640.0).lh(22.0);",
             "const STYLE: TextStyle = TextStyle::new(18.0, 700.0).lh(26.0);"),
            ("struct Theme; impl Theme { pub const ACCENT: &str = \"#1264A3\"; pub const PAD: f32 = 8.0; }",
             "struct Theme; impl Theme { pub const ACCENT: &str = \"#00AA88\"; pub const PAD: f32 = 12.0; }"),
            ("fn view() -> f32 { const PAD: f32 = 8.0; PAD }",
             "fn view() -> f32 { const PAD: f32 = 16.0; PAD }"),
            ("#[doc = \"spacing\"] #[allow(dead_code)] pub const GAP: f32 = 4.0;",
             "#[doc = \"spacing\"] #[allow(dead_code)] pub const GAP: f32 = 8.0;"),
        ]
        for (before, after) in edits {
            #expect(RustLayoutGuard.check(before, after) == .compatible, "\(before) → \(after)")
        }
    }

    @Test func signatureOrStorageChangesThroughConstantsRequireRestart() {
        let edits = [
            ("const PAD: f32 = 12.0;",
             "const PAD: f64 = 12.0;"),
            ("const PAD: f32 = 12.0;",
             "pub const PAD: f32 = 12.0;"),
            ("const PAD: f32 = 12.0;",
             "const GAP: f32 = 12.0;"),
            ("pub const BG: [f32; 4] = [0.0; 4];",
             "pub const BG: [f32; 3] = [0.0; 3];"),
            ("const N: usize = 8; struct S { buf: [u8; N] }",
             "const N: usize = 16; struct S { buf: [u8; N] }"),
            ("const N: usize = 8; struct S { items: ArrayVec<u8, N> }",
             "const N: usize = 16; struct S { items: ArrayVec<u8, N> }"),
            ("const N: usize = 8; fn make() -> [u8; N] { [0; N] }",
             "const N: usize = 16; fn make() -> [u8; N] { [0; N] }"),
            ("const A: usize = 4; const B: usize = A * 2; struct S { buf: [u8; B] }",
             "const A: usize = 8; const B: usize = A * 2; struct S { buf: [u8; B] }"),
            ("const TAG: u8 = 1; #[repr(u8)] enum E { A = TAG, B = 2 }",
             "const TAG: u8 = 3; #[repr(u8)] enum E { A = TAG, B = 2 }"),
            ("#[repr(align(8))] struct S { x: u32 }",
             "#[repr(align(16))] struct S { x: u32 }"),
            ("const N: usize = 8; const fn cap() -> usize { N }",
             "const N: usize = 16; const fn cap() -> usize { N }"),
            ("const PAD: f32 = 12.0; static DEFAULT: f32 = PAD;",
             "const PAD: f32 = 16.0; static DEFAULT: f32 = PAD;"),
            ("const W: f32 = 800.0; fn main() { let _ = W; }",
             "const W: f32 = 900.0; fn main() { let _ = W; }"),
            ("fn view() { const N: usize = 4; struct Local { buf: [u8; N] } }",
             "fn view() { const N: usize = 8; struct Local { buf: [u8; N] } }"),
            ("const PAD: f32 = 12.0;",
             "const PAD: f32 = { static X: u32 = 1; 12.0 };"),
            ("#[cfg(feature = \"a\")] const PAD: f32 = 12.0;",
             "#[cfg(feature = \"a\")] const PAD: f32 = 16.0;"),
            ("const _: usize = 1;",
             "const _: usize = 2;"),
            ("pub const ACCENT: Color = Color::hex(0x1264A3);",
             "pub const ACCENT: Color = Color::rgb(1.0, 0.0, 0.0);"),
            ("pub const S: Holder = Holder { buf: [0u8; 4] };",
             "pub const S: Holder = Holder { buf: [0u8; 8] };"),
            ("pub const MAX_ITEMS: usize = 8;",
             "pub const MAX_ITEMS: usize = 16;"),
            ("pub const TAG: u8 = 1;",
             "pub const TAG: u8 = 2;"),
            ("mod child; const MAX_ITEMS: usize = 8;",
             "mod child; const MAX_ITEMS: usize = 16;"),
            ("static PAD: f32 = 12.0;",
             "static PAD: f32 = 16.0;"),
        ]
        for (before, after) in edits {
            #expect(RustLayoutGuard.check(before, after) == .restartNeeded, "\(before) → \(after)")
        }
    }

    @Test func standaloneGuardUsesCrateContextAndReturnsEditorStatusCodes() throws {
        let project = try ProjectScratch()
        defer { project.remove() }
        let args = ["old.rs", "new.rs"].map { project.url($0).path }
        let context = ["--crate-dir", project.url("src").path, "--edited", project.url("src/theme.rs").path]
        func exitCode(_ args: [String]) -> Int32 {
            do { try DevGuardCommand.run(args); return 0 }
            catch { return (error as? CLIError)?.code ?? -1 }
        }
        try project.write("old.rs", "pub const COLOR: u32 = 1;")
        try project.write("new.rs", "pub const COLOR: u32 = 2;")
        #expect(exitCode(args) == 3)
        #expect(exitCode(args + context) == 3)
        for path in ["src/theme.rs", "src/.git/skip.rs", "src/target/skip.rs", "src/node_modules/skip.rs"] {
            try project.write(path, "struct Incomplete {")
        }
        try project.write("src/panel/view.rs", "fn view() -> u32 { crate::theme::COLOR }")
        #expect(exitCode(args + context) == 0)
        try project.write("src/panel/view.rs", "struct State { bytes: [u8; crate::theme::COLOR as usize] }")
        #expect(exitCode(args + context) == 3)
        try project.write("new.rs", "fn view(")
        #expect(exitCode(args + context) == 2)
        #expect(exitCode(args + ["--crate-dir"]) == 2)
        #expect(exitCode(args + ["--unknown"]) == 2)
    }

    @Test func crateContextResolvesPublicConstantsTransitivelyAndAfterRenaming() {
        let before = "pub const ACCENT_HEX: u32 = 0x1264A3; pub const MAX_ITEMS: usize = 8;"
        let accent = before.replacingOccurrences(of: "0x1264A3", with: "0xFF5500")
        let count = before.replacingOccurrences(of: "= 8;", with: "= 16;")
        let siblings = [
            "fn view() -> u32 { crate::theme::ACCENT_HEX }",
            "pub struct State { pub buf: [u8; crate::theme::MAX_ITEMS] }",
        ]
        #expect(RustLayoutGuard.check(before, accent, siblings: siblings) == .compatible)
        #expect(RustLayoutGuard.check(before, count, siblings: siblings) == .restartNeeded)
        let alias = "use crate::theme::ACCENT_HEX as COLOR; pub enum E { A = COLOR as isize }"
        #expect(RustLayoutGuard.check(before, accent, siblings: [alias]) == .restartNeeded)
        let transitive = [
            "pub const DOUBLE: usize = crate::a::BASE * 2;",
            "pub struct Buf { data: [u8; crate::b::DOUBLE] }",
        ]
        #expect(RustLayoutGuard.check("pub const BASE: usize = 4;", "pub const BASE: usize = 8;",
                                      siblings: transitive) == .restartNeeded)
    }
}
