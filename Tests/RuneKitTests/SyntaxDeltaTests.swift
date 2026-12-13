import Foundation
import Testing
import Rune
import RuneHighlights
@testable import RuneKit

@Suite("Dedicated and automatic syntax, compact streaming ink", .serialized)
struct SyntaxDeltaTests {
    private func sharesStorage<T>(_ a: [T], _ b: [T]) -> Bool {
        a.withUnsafeBufferPointer { lhs in
            b.withUnsafeBufferPointer { rhs in lhs.baseAddress == rhs.baseAddress && lhs.count == rhs.count }
        }
    }

    @Test func autoAndExplicitlyPlainFilesRespectDedicatedCompoundAliases() throws {
        let auto = [
            "src/effect.blood", "src/kernel.mojo", "src/main.odin", "src/Basic.lean", "prisma/schema.prisma",
            "policy.cue", "scripts/build.nu", "src/main.v", "config.kdl", "scene.ron", "wit/world.wit",
            "rpc.capnp", "rtl/alu.sv", "app.coffee", "app.cr", "main.d", "Main.hx", "init.luau",
            "sources/coin.move", "src/Main.purs", "app.raku", "views/page.templ", "src/hello.🔥",
            "src/file.m", "scripts/run.pl", "manifests/site.pp", "arch/boot.s",
        ]
        for path in auto { #expect(Syntax.langForPath(path) == "auto", "\(path)") }
        let dedicated = [
            "shaders/blur.wgsl": "wgsl", "math/solve.jl": "julia", "contracts/Vault.sol": "solidity",
            "assets/icon.svg": "xml", "ASSETS/ICON.SVG": "xml", "schema/feed.xsd": "xml",
            "kernels/gemm.cu": "cuda", "kernels/gemm.cuh": "cuda", "src/main.c3": "c3",
            "build.zig.zon": "zig", "app/build.gradle": "groovy", "build.sbt": "scala",
            "deps.edn": "clojure", "include/vec.hxx": "cpp", "shaders/cull.comp": "glsl",
            "shaders/wire.geom": "glsl", "scenes/main.tscn": "gdresource", "shaders/fog.gdshaderinc": "gdshader",
            "SRC/FOO.RS": "rust", "SRC\\MAIN.PY": "python", "MAKEFILE": "makefile",
            "cmakelists.txt": "cmake", "app.COMPONENT.TS": "angular-ts",
        ]
        for (path, name) in dedicated { #expect(Syntax.langForPath(path) == name, "\(path)") }
        let plain = [
            "notes.txt", "server.log", "data.csv", "data.tsv", "Cargo.lock", ".env", ".env.local",
            ".ENV.PRODUCTION", "app.env", "app.ini", "app.cfg", "app.conf", ".gitignore", "LICENSE",
            "LICENSE.MIT", "LICENSE.Apache-2.0", "license.bsd", "COPYING.LESSER", "copying.gpl3",
            "README", "AUTHORS", "CHANGELOG", "CODEOWNERS", "src/foo.rs~", "MAIN.PY~", "Makefile~",
            "figure.ps", "FIGURE.PS", "movie.srt", "captions.vtt", "mail.eml", "archive.mbox",
            "docs/guide.adoc", "docs/guide.asciidoc", "notes/todo.org", "docs/index.rst",
        ]
        for path in plain { #expect(Syntax.langForPath(path) == nil, "\(path)") }
        let session = SyntaxSession.forPath("src/effect.blood", source:
            "@derive(Debug)\npub fn greet<'a>(s: &'a str) -> Option<u32> { Some(0x2A) }\n")
        #expect(session.langName == "auto")
        session.flush()
        let first = try #require(session.lineHighlights(0))
        #expect(first.status == .ready)
        #expect(first.highlights.first == .init(range: 0..<7, paint: .kind(.attribute)))
        let body = try #require(session.lineHighlights(1))
        let line = "pub fn greet(x: u32) -> bool { true }"
        let ref = DiffLineRef(side: .new, line: 1)
        func diff(_ path: String) -> DiffState {
            DiffState(diff: FileDiff.fromTexts(path: path, old: "", new: line + "\n"))
        }
        #expect(!diff("src/effect.blood").lineHighlights(file: 0, at: ref, text: line).runs.isEmpty)
        #expect(diff("docs/notes.txt").lineHighlights(file: 0, at: ref, text: line).runs.isEmpty)
        for kind: Syntax in [.keyword, .function, .type, .number] {
            #expect(body.highlights.contains(where: { $0.paint == .kind(kind) }))
        }
    }

    @Test func compactAndFullUseOneSourceLeaseAndDistinctStorage() throws {
        Syntax.restSyntaxCache()
        defer { Syntax.restSyntaxCache() }
        let highlighter = SyntaxHighlighter.builtin
        let code = "func greet(_ name: String) { print(name) }\n"
        let theme = SyntaxTheme.neutral(dark: false)
        let (owner, tokens) = highlighter.highlightWithSource(language: "swift", code: code)
        #expect(owner.leasedBytes == code.utf8.count)
        let copy = String(decoding: Array(code.utf8), as: UTF8.self)
        let rich = highlighter.sharedSpans(language: "swift", code: copy, theme: theme, offset: 6)
        let ink = try #require(highlighter.sharedColorSpans(language: "swift", code: copy, theme: theme, offset: 6))
        #expect(!ink.isEmpty)
        #expect(ink.map { $0.toSpan() } == rich)
        #expect(theme.colorSpansShared(tokens, offset: 6) == ink)
        for compact in [false, true] {
            #expect(highlighter.cachedSpanSource(
                language: "swift", code: copy, theme: theme, offset: 6, compact: compact
            ) === owner)
        }
        let same = try #require(highlighter.sharedColorSpans(language: "swift", code: code, theme: theme, offset: 6))
        #expect(sharesStorage(ink, same))
        let weighted = theme.withWeight(.keyword, 600)
        #expect(weighted.hasWeights)
        #expect(highlighter.sharedColorSpans(language: "swift", code: code, theme: weighted) == nil)
        #expect(highlighter.colorSpansStreaming(language: "swift", code: code, theme: weighted) == nil)
        #expect(weighted.colorSpansShared(tokens) == nil)
        #expect(theme.colorSpans(tokens, offset: Int.max).isEmpty)
        #expect(theme.colorSpans(tokens, offset: -1).isEmpty)
    }

    @Test func emptyAndPlainTagsBypassSettledCachesAndCustomTagsStillReachClosures() {
        Syntax.restSyntaxCache()
        defer { Syntax.restSyntaxCache() }
        let theme = SyntaxTheme.neutral(dark: false)
        // A rest request may retain entries owned by another live window.
        // Use a unique identity and verify both this source and total usage.
        let builtin = SyntaxHighlighter.builtin.key("plain-bypass")
        let before = SyntaxHighlighter.cacheStats
        let spansBefore = SyntaxHighlighter.sharedSpanCacheStats
        for lang: String? in [nil, "", "plain", "text", "txt"] {
            #expect(builtin.sharedSpans(language: lang, code: "# 1", theme: theme).isEmpty)
            #expect(builtin.sharedColorSpans(language: lang, code: "# 1", theme: theme) == [])
            #expect(builtin.colorSpansStreaming(language: lang, code: "# 1", theme: theme) == [])
            #expect(!builtin.cacheContains(language: lang, code: "# 1"))
            #expect(builtin.cachedSpanSource(language: lang, code: "# 1", theme: theme, compact: true) == nil)
        }
        #expect(SyntaxHighlighter.cacheStats == before)
        #expect(SyntaxHighlighter.sharedSpanCacheStats == spansBefore)
        let scopes = Syntax.lexBuiltinUncached(language: "swift", code: "let value = 2\n")
        #expect(!scopes.isEmpty)
        #expect(Syntax.lexerState.streams.isEmpty && Syntax.lexerState.last.isEmpty)
        #expect(SyntaxHighlighter.cacheStats == before)
        let custom = SyntaxHighlighter { _, _ in [.init(range: 2..<3, paint: .kind(.number))] }
        let expected = [ColorSpan(6, 7, theme.color(for: .number))]
        #expect(custom.colorSpansStreaming(language: nil, code: "# 1", theme: theme, offset: 4) == expected)
        #expect(custom.sharedColorSpans(language: "txt", code: "# 1", theme: theme, offset: 4) == expected)
    }

    @Test func compactConversionsRemainIncrementalAndRetainCopiesAcrossTailEdits() throws {
        Syntax.resetLexersAndCount()
        defer { Syntax.resetLexersAndCount() }
        let highlighter = SyntaxHighlighter.builtin
        let theme = SyntaxTheme.neutral(dark: true)
        var code = "let π = 3.14\r\n"
        let a = try #require(highlighter.colorSpansStreaming(language: "swift", code: code, theme: theme))
        let b = try #require(highlighter.colorSpansStreaming(language: "swift", code: code, theme: theme))
        #expect(sharesStorage(a, b))
        let old = a
        for addition in ["let x", " = ", "9\n", "/* test", " */\n", "x + 2"] {
            code += addition
            let ink = try #require(highlighter.colorSpansStreaming(language: "swift", code: code, theme: theme))
            let full = highlighter.certifiedSpansStreaming(language: "swift", code: code, theme: theme)
            #expect(ink.map { $0.toSpan() } == full.asSlice)
            #expect(a == old)
        }
        #expect(Syntax.lexerState.streams.count == 1)
    }

    @Test func settledPrefixChecksInteriorBytesAndSplitWordBoundaries() {
        let bytes = Array("fn café() { 录制(); }\r\n".utf8)
        var expected = Syntax.SettledPrefixHash()
        bytes.withUnsafeBufferPointer { expected.update($0) }
        for split in 0...bytes.count {
            var hash = Syntax.SettledPrefixHash()
            bytes.withUnsafeBufferPointer {
                hash.update(.init(rebasing: $0.prefix(split)))
                hash.update(.init(rebasing: $0.dropFirst(split)))
            }
            #expect(hash.finish() == expected.finish())
        }
        let lines = String(repeating: "let x = 2\r\n", count: 12)
        let code = lines + "let x = 7\r\n" + lines
        let stream = Syntax.CachedStream(language: .swift, code: code + "tail")
        #expect(stream.continues(code))
        #expect(stream.continues(code + "new tail"))
        #expect(!stream.continues(lines + "let x = 6\r\n" + lines + "tail"))
        #expect(!stream.continues(lines))
        #expect(!stream.continues(code.replacingOccurrences(of: "\r\n", with: "\n")))
    }

    @Test func softTrimAndIdleRestReleaseInactiveStreamsAndFreezeOnlyReadySiblings() {
        let rt = Runtime<Int>(state: 0, viewport: .init(10, 10)) { _, _ in el() }
        func advance(_ now: Double) {
            rt.update(at: now) { value, _ in value += 1 }
            rt.frame(at: now)
        }
        advance(0)
        let lexer = Syntax.LexerState()
        _ = lexer.highlightsStreaming(language: .swift, code: "let x = 1\n")
        for _ in 0..<3 { lexer.trimUnused() }
        #expect(lexer.streams.count == 1)
        advance(1)
        lexer.trimUnused()
        #expect(lexer.streams.count == 1)
        _ = lexer.highlightsStreaming(language: .swift, code: "let x = 1\nlet y = 2\n")
        advance(2)
        lexer.trimUnused()
        #expect(lexer.streams.count == 1)
        lexer.trimUnused()
        #expect(lexer.streams.isEmpty)
        _ = lexer.highlightsStreaming(language: .swift, code: "let x = 2\n")
        lexer.rest()
        #expect(lexer.streams.isEmpty && lexer.last.isEmpty)
        #expect(lexer.gaugeBytes == 0)

        var pool = SyntaxSessionPool<Int>()
        let ready = pool.open(1, language: "rust", source: "fn main() {}\n")
        ready.flush()
        let active = pool.open(2, language: "rust", source: "fn other() {}\n")
        active.flush()
        pool.trimUnused()
        #expect(ready.isCompact)
        #expect(!active.isCompact)
        #expect(!active.updateWebLexer())
    }
}
