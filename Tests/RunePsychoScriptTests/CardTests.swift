#if !RunePsychoScriptRuntimeOnly
import Foundation
import Testing
import Rune
@testable import RunePsychoScript

@Suite("PsychoScript source diagnostics")
struct CardTests {
    @Test func stackAndCompilerFormats() {
        func location(_ message: String) -> RunePsychoScript.SourceLocation? {
            RunePsychoScript.SourceLocation.extract(message) { ["init.ts", "views/row.ts"].contains($0) }
        }
        #expect(location("TypeError: bad\n    at internal (=rune-psychoscript:9:1)\n    at render (init.ts:12:5)") ==
                .init(file: "init.ts", line: 12, column: 5))
        #expect(location("views/row.ts:7:11: unexpected token") == .init(file: "views/row.ts", line: 7, column: 11))
        #expect(location("init.ts: Unexpected identifier (4:9)") == .init(file: "init.ts", line: 4, column: 9))
        #expect(location("at init.ts:3") == .init(file: "init.ts", line: 3, column: nil))
        #expect(location("at missing.js:1:2") == nil)
    }

    @Test func alignedSnippetAndEOFCaret() throws {
        let src = "line 1\nline 2\nline 3\n\tconst x = bad();\nline 5\nline 6\nline 7\n"
        let snippet = try #require(ScriptSnippet(src, .init(file: "init.ts", line: 4, column: 12)))
        #expect(snippet.lines.map(\.number) == [2, 3, 4, 5, 6])
        #expect(snippet.lines[2].isError)
        #expect(snippet.lines[2].caret == "            ^")
        let end = try #require(ScriptSnippet(src, .init(file: "init.ts", line: 8, column: 1)))
        #expect(end.lines.last?.number == 7 && end.lines.last?.isError == true)
        let long = String(repeating: "x", count: 256) + "BOOM" + String(repeating: "z", count: 240)
        let line = try #require(ScriptSnippet(long, .init(file: "init.ts", line: 1, column: 257))?.lines.first)
        #expect(line.code.count <= 120)
        #expect(line.code.contains("BOOM"))
        #expect(line.caret?.prefix(while: { $0 == " " }).count == line.code.prefix(while: { $0 != "B" }).count)
    }

    @Test func utf16AndWideCharacters() throws {
        let src = "    const s = \"🚀✨\" + (null as any).x;\n"
        let line = try #require(ScriptSnippet(src, .init(file: "init.ts", line: 1, column: 24))?.lines.first)
        #expect(line.caret == String(repeating: " ", count: 24) + "^")
        do {
            _ = try Sources().with("init.ts", "    const s = \"🚀✨\" + <any>null;\n").compile()
            Issue.record("angle bracket assertion accepted")
        } catch let error as ScriptError {
            #expect(error.message.contains("init.ts:1:23:"))
        }
    }

    @Test func runtimeCopyStackAndRetry() throws {
        let script = Script("card", Sources().with("init.ts", """
            import ui from '@rune/ui';
            interface State { count: number; }
            const state: State = { count: 0 };
            function fail(): string {
              const missing: any = null;
              return missing.explode();
            }
            export default { render() { return ui.text(fail()); }};
            """))
        let rt = Runtime(state: script, viewport: Vec2(640, 480), pixelScale: 1) { s, cx in s.view(cx) }
        _ = rt.frame(at: 0)
        #expect(rt.presented("js-error-snippet") != nil)
        func click(_ key: String, at time: Double) throws {
            let point = try #require(rt.find(key))
            rt.pointerDown(at: point, at: time)
            rt.pointerUp(at: point, at: time + 0.001)
            _ = rt.frame(at: time + 0.016)
        }
        try click("js-copy-stack", at: 0.001)
        #expect(rt.clipboard.text.contains("init.ts:6:"))
        #expect(rt.clipboard.text.contains("\n    at fail ("))
        #expect(script.error?.summary.contains("init.ts:") != true)
        try click("js-reload", at: 0.032)
        #expect(script.metrics.reloads == 1)
    }

    @Test func oversizedModuleFailsBeforeTransform() {
        let source = String(repeating: "a", count: 2 * 1024 * 1024 + 16)
        #expect(throws: ScriptError.syntax("init.ts: module exceeds maximum size (2097152 bytes)")) { try Sources().with("init.ts", source).compile() }
    }
}
#endif
