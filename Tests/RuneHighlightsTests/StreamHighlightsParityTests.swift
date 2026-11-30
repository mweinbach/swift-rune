import Foundation
import Testing
@testable import RuneHighlights

@Suite("RuneHighlights Stream Parity Tests")
struct StreamHighlightsParityTests {
    private static func lang(_ name: String) -> Language {
        Language.fromName(name)!
    }

    /// Sources whose constructs span lines (block comments, strings, template literals, embedded
    /// languages), with characters of one to four UTF-8 bytes and UTF-16 surrogate pairs.
    private static let sources: [(String, String)] = [
        (
            "rust",
            "/* a block\n   comment ✓ */\nfn main() {\n    let s = \"multi\nline 🎉 string\";\n    let r = r#\"raw\n\"#;\n    // done é\n    if a < b { f(x, [1, 2]) }\n}\n"
        ),
        (
            "typescript",
            "/**\n * @param {string} a 日本\n */\nconst t = `one ${ a ? `two ${ {b: 1}.b }` : '😀' }\nthree`;\nconst re = /a+\\/b/g;\nfunction f<T>(x: T): T { return x }\n"
        ),
        (
            "python",
            "def f(x):\n    \"\"\"Doc\n    🐍 spans\n    lines\"\"\"\n    return f\"{x!r:>{10}} ü\" + '''a\nb'''\n"
        ),
        (
            "c",
            "#define M(a) \\\n    ((a) + 1)\n/* open\n * ∑ */ int main(void) { return M(2); }\n"
        ),
        (
            "html",
            "<p class=\"a\">hé</p>\n<script>\nconst x = `a\n${1}`; /* c\n */\n</script>\n<style>\np { color: red; }\n</style>\n"
        ),
        (
            "markdown",
            "# Title ✨\n\nSome *em* and `code`.\n\n```rust\nlet a = \"b\nc\";\n```\n\n> quote\n"
        ),
    ]

    private static func utf8Prefix(_ src: String, byteLimit: Int) -> (String, Int) {
        let utf8 = src.utf8
        let total = utf8.count
        var end = min(byteLimit, total)
        while end < total {
            let idx = utf8.index(utf8.startIndex, offsetBy: end)
            if (utf8[idx] & 0xC0) != 0x80 {
                break
            }
            end += 1
        }
        let endIdx = utf8.index(utf8.startIndex, offsetBy: end)
        return (String(src[..<endIdx]), end)
    }

    @Test func streamMatchesOneShotLexingAtEveryPrefix() {
        let highlighter = Highlighter()
        for (name, src) in Self.sources {
            let language = Self.lang(name)
            var stream = HighlightStream(language: language)
            var idx = src.unicodeScalars.startIndex
            while idx < src.unicodeScalars.endIndex {
                idx = src.unicodeScalars.index(after: idx)
                let prefix = String(src[..<idx])
                #expect(
                    stream.highlight(prefix) == highlighter.highlight(prefix, language: language),
                    "Mismatch for \(name) at prefix \(prefix.debugDescription)"
                )
            }
            #expect(!stream.highlight(src).isEmpty, "\(name) should have tokens")
        }
    }

    @Test func streamMatchesOneShotLexingInChunksOfSeveralLines() {
        let highlighter = Highlighter()
        for (name, src) in Self.sources {
            let language = Self.lang(name)
            let totalBytes = src.utf8.count
            for stride in [5, 17, 41, 97] {
                var stream = HighlightStream(language: language)
                var end = 0
                while end < totalBytes {
                    let (prefix, nextEnd) = Self.utf8Prefix(src, byteLimit: end + stride)
                    end = nextEnd
                    #expect(
                        stream.highlight(prefix) == highlighter.highlight(prefix, language: language),
                        "Mismatch for \(name), stride \(stride), prefix \(prefix.debugDescription)"
                    )
                }
            }
        }
    }

    @Test func streamStartsOverOnSourceThatDoesNotContinueItsOwn() {
        let highlighter = Highlighter()
        let rust = Self.lang("rust")
        var stream = HighlightStream(language: rust)
        _ = stream.highlight("/* never\nclosed\nlet a")
        for src in ["let b = 1;\nfn f() {}\n", "fn", "/* never\nclosed\nlet a = 2;\n"] {
            #expect(stream.highlight(src) == highlighter.highlight(src, language: rust), "\(src.debugDescription)")
        }
    }

    @Test func freshModuleKeepsNothingAboveItsFirstPage() {
        let wasm = WasmHighlightsModule()
        #expect(wasm.mem[wasmInputOffset...].allSatisfy { $0 == 0 })
    }

    @Test func streamKeepsMemoryBoundedAndStatePastLargeSource() throws {
        let rust = Self.lang("rust")
        let line = "let a = [1, 2, 3]; let b = \"x\" + f(c, d);\n"
        var src = String(repeating: line, count: 48_000)
        src.append("let s = \"open\n")

        // Lexing this much at once grows the module past what a stream keeps.
        let probe = WasmHighlightsModule()
        _ = try wasmRecords(probe, language: rust, source: src, stream: true)
        #expect(probe.mem.count > wasmKeepPages * wasmPageSize, "the source should grow memory past the cap")

        var stream = HighlightStream(language: rust)
        _ = stream.highlight(src)
        let wasmBytes1 = try #require(stream.wasmMemoryByteCount)
        #expect(wasmBytes1 <= wasmKeepPages * wasmPageSize, "\(wasmBytes1 / wasmPageSize) pages")

        // The string opened on the last line carries over the trim, and a long unfinished line
        // keeps the tail's memory bounded too.
        src.append("still the string\";\nlet v = [")
        src.append(String(repeating: "1, a, \"s\", ", count: 200_000))
        let got = stream.highlight(src)
        let wasmBytes2 = try #require(stream.wasmMemoryByteCount)
        let tailBytes = try #require(stream.tailMemoryByteCount)
        #expect(wasmBytes2 <= wasmKeepPages * wasmPageSize)
        #expect(tailBytes <= wasmKeepPages * wasmPageSize)
        #expect(got == Highlighter().highlight(src, language: rust), "the stream must lex as one-shot does")
    }

    @Test func namesMatchIgnoringASCIICase() {
        for (name, language) in Language.aliases {
            let asciiUpper = String(name.unicodeScalars.map { scalar in
                if scalar.value >= 0x61 && scalar.value <= 0x7A {
                    return Character(UnicodeScalar(scalar.value - 0x20)!)
                }
                return Character(scalar)
            })
            #expect(Language.fromName(asciiUpper) == language, "\(name)")
        }
        #expect(Language.fromName("TypeScript") == Self.lang("ts"))
        #expect(Language.fromName("C++") == Self.lang("cpp"))
        #expect(Language.fromName("TEXT") == .plain)
        for invalid in ["", "rusty", "rus", "ru\u{017F}t", "Rust "] {
            #expect(Language.fromName(invalid) == nil, "\(invalid.debugDescription)")
        }
    }

    @Test func streamPlainEmptyRepeatAndTruncationMatchOneShot() {
        var plain = HighlightStream(language: .plain)
        for src in ["", "let x = 1;\n", "let x = 1;\nlet y = 2"] {
            #expect(plain.highlight(src).isEmpty)
        }

        let highlighter = Highlighter()
        let rust = Self.lang("rust")
        var stream = HighlightStream(language: rust)
        let steps = [
            "",
            "let a = \"🎉\";\n",
            "let a = \"🎉\";\n",
            "let a = \"🎉\";\nlet b = \"é日\"",
            "let a = \"🎉\";\nlet b = \"é日\"",
            "let a = \"🎉\";\n",
            "let a = \"🎉\";\nlet b = \"é日\";\nlet c = 3;\n",
            "let a = \"🎉\";\n",
            "",
            "fn ok() { let x = 1; }\n",
        ]
        for src in steps {
            #expect(stream.highlight(src) == highlighter.highlight(src, language: rust), "\(src.debugDescription)")
        }
    }

    @Test func streamHighlightRunsMatchesOneShotAndReportsDeltas() {
        let highlighter = Highlighter()
        for (name, src) in Self.sources {
            let language = Self.lang(name)
            let totalBytes = src.utf8.count
            let expectedSettledBytes = src.utf8.lastIndex(of: 0x0A).map {
                src.utf8.distance(from: src.utf8.startIndex, to: $0) + 1
            } ?? 0

            for stride in [1, 7, 29, 73] {
                var stream = HighlightStream(language: language)
                var settled: [HighlightSpan] = []
                var end = 0
                while end < totalBytes {
                    let (prefix, nextEnd) = Self.utf8Prefix(src, byteLimit: end + stride)
                    end = nextEnd
                    let step = stream.highlightRuns(prefix)
                    #expect(step.kept <= step.settled.count)
                    #expect(step.settled.count + step.tail.count == step.all.count)
                    #expect(step.kept + step.newlySettled.count == step.settled.count)
                    if step.reset {
                        #expect(step.kept == 0)
                        settled.removeAll(keepingCapacity: true)
                    } else {
                        #expect(step.kept == settled.count)
                    }
                    settled.append(contentsOf: step.newlySettled)
                    var rebuilt = settled
                    rebuilt.append(contentsOf: step.tail)
                    let want = highlighter.highlight(prefix, language: language)
                    #expect(step.all == want, "\(name) stride \(stride) end \(end)")
                    #expect(rebuilt == want, "\(name) delta rebuild stride \(stride) end \(end)")
                }
                #expect(stream.settledBytes == expectedSettledBytes)
            }
        }
    }

    @Test func streamHighlightRunsResetPlainAndTruncation() {
        var plain = HighlightStream(language: .plain)
        let p = plain.highlightRuns("let x = 1;\n")
        #expect(p.reset)
        #expect(p.kept == 0)
        #expect(p.all.isEmpty)
        #expect(p.settled.isEmpty)
        #expect(p.newlySettled.isEmpty)
        #expect(p.tail.isEmpty)

        var stream = HighlightStream(language: Self.lang("rust"))
        let r1 = stream.highlightRuns("let a = 1;\nlet b = 2")
        #expect(r1.reset)
        #expect(r1.kept == 0)
        let settled1 = r1.settled.count
        #expect(settled1 > 0 && !r1.tail.isEmpty)

        // Truncating the unfinished tail keeps settled runs without resetting.
        let r2 = stream.highlightRuns("let a = 1;\n")
        #expect(!r2.reset)
        #expect(r2.kept == settled1)
        #expect(r2.newlySettled.isEmpty)
        #expect(r2.tail.isEmpty)

        // Exact repeat is a zero-delta continuation.
        let r3 = stream.highlightRuns("let a = 1;\n")
        #expect(!r3.reset)
        #expect(r3.kept == settled1)
        #expect(r3.newlySettled.isEmpty)
        #expect(r3.tail.isEmpty)

        // Extending adds only the new line.
        let r4 = stream.highlightRuns("let a = 1;\nlet c = 3;\n")
        #expect(!r4.reset)
        #expect(r4.kept == settled1)
        #expect(!r4.newlySettled.isEmpty)
        #expect(r4.tail.isEmpty)

        // Truncating into settled lines resets the stream.
        let r5 = stream.highlightRuns("let a = 1;\n")
        #expect(r5.reset)
        #expect(r5.kept == 0)
        #expect(r5.settled.count == settled1)
        #expect(r5.newlySettled.count == settled1)

        // Empty source resets cleanly.
        let r6 = stream.highlightRuns("")
        #expect(r6.reset && r6.kept == 0 && r6.all.isEmpty)
    }

    @Test func streamHighlightRuns5kLinesReportsLinearDeltas() {
        let rust = Self.lang("rust")
        let line = "let x = f(a, 1) + 2;\n"
        var src = ""
        src.reserveCapacity(line.utf8.count * 5_000)
        var stream = HighlightStream(language: rust)
        var deltaRuns = 0
        var finalRuns = 0
        for i in 0..<5_000 {
            src.append(line)
            // Step every 10 lines (500 chunks), Markdown-style without trailing \n on the last line.
            if i % 10 == 9 {
                let slice: String
                if i + 1 == 5_000 {
                    slice = src
                } else {
                    slice = String(src.dropLast())
                }
                let step = stream.highlightRuns(slice)
                if i > 10 {
                    #expect(!step.reset, "chunk \(i) must continue the stream")
                }
                deltaRuns += step.newlySettled.count + step.tail.count
                finalRuns = step.all.count
            }
        }
        let want = Highlighter().highlight(src, language: rust)
        #expect(stream.highlightRuns(src).all == want)
        #expect(finalRuns > 20_000, "expected >20k runs, got \(finalRuns)")
        // Each settled run is emitted once in newlySettled; at most one line per chunk is also in tail.
        #expect(
            deltaRuns < finalRuns * 2,
            "expected linear delta runs (< 2x final \(finalRuns)), got \(deltaRuns)"
        )
    }
}
