import Testing
@testable import RuneHighlights

@Suite("Universal code highlighting and incremental document state")
struct AutoHighlightTests {
    private let example = ####"""
    //! Module inner doc comment
    /// Algebraic effect handler in Blood 🎉
    /* Outer block /* nested /* deep */ inner */ still outer */
    @derive(Clone, Debug)
    #[inline]
    pub effect Console {
        fn print(msg: &str) -> void;
    }

    pub fn greet<'a, 'b>(name: &'a str, alt: &'b [u8], count: u32) -> Option<&'a str> {
        const MAX_RETRIES: usize = 0xFF_00;
        let mask = 0b1010_0101 + 0o755 + 3.14 + 1e-9 + 64usize;
        if count == 0 {
            return None;
        }
        let ch = 'x';
        let nl = '\n';
        let banner = "hello\n\u{1F389}\"done";
        let multi = """
            line one \t
            line two
        """;
        let raw = `template
            body`;
        'outer: loop {
            if true && !false {
                break 'outer;
            }
        }
        let field_ok = self.handle + item.type;
        handle {
            perform Console.print(banner);
            format!(banner);
            alloc::<GrowTrack>(mask);
            Some(name)
        } with Console {
            print(m) => resume(Ok(m))
        }
    }

    """####

    private func tokens(_ text: String) -> [HighlightToken.Kind: [String]] {
        let bytes = Array(text.utf8)
        var previous = 0
        var result: [HighlightToken.Kind: [String]] = [:]
        for span in Highlighter().highlight(text, language: .auto) {
            let r = span.utf8Range
            #expect(r.lowerBound >= previous && r.upperBound <= bytes.count && !r.isEmpty)
            let slice = bytes[r]
            #expect(String(validating: slice, as: UTF8.self) != nil)
            #expect(!slice.contains(10) && !slice.contains(13))
            #expect(span.token.kind != .none)
            result[span.token.kind, default: []].append(String(decoding: slice, as: UTF8.self))
            previous = r.upperBound
        }
        return result
    }

    @Test func languageChoice() {
        #expect(Language.auto.name == "auto")
        #expect(Language.auto != .plain)
        #expect(!Language.all.contains(.auto))
        #expect(!Language.aliases.contains { $0.1 == .auto })
        #expect(Language.fromName("blood") == nil)
        #expect(Language.fromName("auto") == nil)
        for name in ["rust", "RS", "typescript", "ts", "python", "c++", "wgsl", "jl", "sol", "msl"] {
            let language = Language.fromNameOrAuto(name)
            #expect(language == Language.fromName(name))
            #expect(language != .plain && language != .auto)
        }
        for name in ["", "   ", "\tTEXT\r\n", "PLAIN", "MATH", "CONSOLE", "TERMINAL"] + Array(AutoLexicon.plainTags) {
            #expect(Language.fromNameOrAuto(name) == .plain)
        }
        for name in ["blood", "BLOOD", " blood ", "mojo", "odin", "lean", "prisma", "cue",
                     "nu", "v", "kdl", "ron", "wit", "capnp", "luau", "move", "purs", "raku", "templ", "AUTO"] {
            #expect(Language.fromNameOrAuto(name) == .auto)
        }
    }

    @Test func effectsNestedCommentsAndEscapes() {
        let lexer = Highlighter()
        #expect(!lexer.highlight(example, language: .auto).isEmpty)
        #expect(lexer.heapBytes == 0)
        let groups = tokens(example)
        let required: [HighlightToken.Kind: [String]] = [
            .commentDoc: ["//! Module inner doc comment", "/// Algebraic effect handler in Blood 🎉"],
            .comment: ["/* Outer block /* nested /* deep */ inner */ still outer */"],
            .attribute: ["@derive", "#[inline]"],
            .keyword: ["pub", "effect", "fn", "const", "let", "with"],
            .keywordControl: ["if", "return", "loop", "break", "handle", "perform", "resume"],
            .constantBuiltin: ["None", "Some", "Ok", "true", "false"],
            .string: ["'x'"],
            .stringEscape: ["\\n", "\\n\\u{1F389}\\\""],
            .number: ["0xFF_00", "0b1010_0101", "0o755", "3.14", "1e-9", "64usize", "0"],
            .constant: ["MAX_RETRIES"],
            .type: ["Clone", "Debug", "Console", "Option", "GrowTrack", "str", "u8", "u32", "usize", "void"],
            .function: ["greet", "print", "format", "alloc"],
        ]
        for (kind, examples) in required {
            for token in examples { #expect(groups[kind]?.contains(token) == true, "Missing \(kind) \(token)") }
        }
        #expect(groups[.label]?.filter { $0 == "'a" }.count == 3)
        #expect(groups[.label]?.filter { $0 == "'b" }.count == 2)
        #expect(groups[.label]?.filter { $0 == "'outer" }.count == 2)
        #expect(groups[.keyword]?.contains("type") == false)
        let extra = tokens("#![forbid(unsafe_code)]\n#include <stdio.h>\nlet tint = #00ff00; # python comment\nx-- + 1 -- lean comment\nlet v = $env;\n")
        #expect(extra[.attribute] == ["#![forbid(unsafe_code)]"])
        #expect(extra[.preproc] == ["#include"])
        #expect(extra[.number]?.contains("#00ff00") == true)
        #expect(extra[.comment] == ["# python comment", "-- lean comment"])
        #expect(extra[.operator]?.contains("--") == true)
        #expect(extra[.variable]?.contains("$env") == true)
    }

    @Test func streamAndByteSlices() {
        for ending in ["\n", "\r\n", "\r"] {
            let source = example.split(separator: "\n", omittingEmptySubsequences: false).joined(separator: ending)
            var session = HighlightSession(.auto, source)
            #expect(session.memoryBytes > 0 && session.memoryBytes < 32_768)
            #expect(session.isPending)
            var sliced = false
            while session.isPending {
                session.step(0..<session.lineCount, budget: .init(maxLines: 1, maxBytes: 1))
                if case .pending(_, midLine: true) = session.phase { sliced = true }
            }
            #expect(sliced)
            let full = Highlighter().highlight(source, language: .auto)
            #expect(session.docTokensInLines(0..<session.lineCount) == full)
            #expect(session.text.utf8.elementsEqual(source.utf8))
            var stream = HighlightStream(language: .auto)
            var text = ""
            for piece in source.split(separator: " ", omittingEmptySubsequences: false) {
                if !text.isEmpty { text.append(" ") }
                text += piece
                #expect(stream.highlightRuns(text).all == Highlighter().highlight(text, language: .auto))
            }
            #expect(stream.wasmMemoryByteCount == nil)
            #expect(stream.tailMemoryByteCount == nil)
            #expect(stream.highlightRuns("let another = 3;").reset)
        }
    }

    @Test func incrementalEditedLinesAndConvergence() throws {
        let source = (0..<80).map { "pub fn item_\($0)(x: u32) -> u32 { x + \($0) }\n" }.joined()
        var session = HighlightSession(.auto, source)
        session.flush()
        let snapshot = session
        let stale = try #require(session.lineTokens(10)).runs
        let edit = try session.applyEdit(.fromLineBytes(.init(2, 7), .init(2, 13), "renamed"))
        #expect(edit.changed && edit.nextPendingLine == 2)
        #expect(session.lineTokens(2)?.runs.isEmpty == true)
        #expect(session.lineTokens(10)?.runs == stale)
        #expect(session.lineStatus(10) == .pending)
        let result = session.step(0..<10, budget: .lines(1))
        #expect(result.linesProcessed == 1 && !result.pending)
        #expect(result.settledLines == 2..<81)
        #expect(session.docTokensInLines(0..<81) == Highlighter().highlight(session.text, language: .auto))
        try session.applyByteEdit(0..<0, "/* ")
        session.flush()
        #expect(session.lineTokens(40)?.runs.map(\.token.kind) == [.comment])
        let pos = LineBytePos(0, try #require(session.lineByteLen(0)))
        try session.applyEdit(.fromLineBytes(pos, pos, " */"))
        session.flush()
        #expect(session.docTokensInLines(0..<81) == Highlighter().highlight(session.text, language: .auto))
        #expect(snapshot.text == source)
        let long = "let x = " + String(repeating: "1 + ", count: 80) + "0; /* open\nstill comment */ pub fn after() {}\n"
        var capped = HighlightSession(.auto, long, config: .init(maxLineBytes: 128))
        capped.flush()
        #expect(capped.lineTokens(0)?.status == .plain)
        #expect(capped.lineTokens(0)?.runs.isEmpty == true)
        #expect(capped.lineTokens(1)?.runs.first?.token.kind == .comment)
        capped.setConfig(.init(maxLineBytes: nil))
        #expect(capped.lineStatus(0) == .ready)
        #expect(capped.docTokensInLines(0..<3) == Highlighter().highlight(long, language: .auto))
        capped.evict()
        #expect(capped.isEvicted && capped.memoryBytes == 0)
    }

    @Test func commentsLifetimesAndCharacterLiterals() {
        for pair in [("'hello world'", "'foo'"), ("'a b'", "'foo'"), ("'hello!'", "';'")] {
            for source in ["[\(pair.0),\(pair.1)]", "INSERT INTO t VALUES (\(pair.0),\(pair.1));"] {
                let result = tokens(source)
                #expect(result[.string] == [pair.0, pair.1])
                #expect(result[.label] == nil)
                #expect(result[.punctuationDelimiter]?.contains(",") == true)
            }
        }
        let result = tokens("pub fn split<'a, 'static>(s: &'a str) -> char { 'outer: loop { break 'outer; } let sep = ','; let c = 'x'; let bch = b'z'; c }")
        #expect(result[.label] == ["'a", "'static", "'a", "'outer", "'outer"])
        #expect(result[.string] == ["','", "'x'", "b'z'"])
        let dash = tokens("--! Lean module doc\n--| Haddock doc\n-- regular comment\nx-- + --y\n")
        #expect(dash[.commentDoc] == ["--! Lean module doc", "--| Haddock doc"])
        #expect(dash[.comment] == ["-- regular comment"])
    }

    @Test func rawStringsConverge() throws {
        #expect(MemoryLayout<AutoLineState>.size <= 2)
        let source = "pub const SHADER: &str = r#\"\n"
            + "    let inner = \"not closed \\\" here\";\n"
            + "    fn still_string() {}\n"
            + "\"#;\n"
            + "pub const NESTED: &str = r##\"line 1 \"# still raw\n"
            + "line 2 \\\"\"##;\n"
            + "pub fn after_raw(x: u32) -> u32 { x + 1 }\n"
        let groups = tokens(source)
        #expect(groups[.string] == [
            "r#\"", "    let inner = \"not closed \\\" here\";", "    fn still_string() {}",
            "\"#", "r##\"line 1 \"# still raw", "line 2 \\\"\"##",
        ])
        #expect(groups[.function]?.contains("after_raw") == true)
        #expect(groups[.stringEscape] == nil)
        var session = HighlightSession(.auto, source)
        while session.isPending { session.step(0..<session.lineCount, budget: .bytes(1)) }
        #expect(session.docTokensInLines(0..<session.lineCount) == Highlighter().highlight(source, language: .auto))

        let sample = "let s = r#\"\nalpha\n\"#;\npub fn tail() -> u32 { 7 }\n"
        session.reset(sample)
        session.flush()
        #expect(session.lineTokens(3)?.runs.contains { $0.token.kind == .keyword } == true)
        try session.applyEdit(.fromLineBytes(.init(2, 0), .init(2, 2), ""))
        session.flush()
        #expect(session.lineTokens(3)?.runs.map(\.token.kind) == [.string])
        #expect(session.docTokensInLines(0..<5) == Highlighter().highlight(session.text, language: .auto))
        try session.applyEdit(.fromLineBytes(.init(2, 0), .init(2, 0), "\"#"))
        session.flush()
        #expect(session.text == sample)
        try session.applyEdit(.fromLineBytes(.init(0, 8), .init(0, 11), "0"))
        session.flush()
        #expect(session.lineTokens(1)?.runs.isEmpty == true)
        #expect(session.docTokensInLines(0..<5) == Highlighter().highlight(session.text, language: .auto))
    }

    @Test func coalescingLineEndingsInvalidatesState() throws {
        for edit in [SessionEdit.fromLineBytes(.init(1, 0), .init(1, 1), ""), .fromUTF16(.init(1, 0), .init(1, 1), "")] {
            var session = HighlightSession(.auto, "a\rX\nb")
            session.flush()
            try session.applyEdit(edit)
            session.flush()
            #expect(session.lineCount == 2)
            #expect(session.lineEnding(0) == .crlf)
            #expect(session.lineEnding(1) == LineEnding.none)
            #expect(session.lineByteOffset(1) == 3)
            #expect(session.text == "a\r\nb")
        }
        var session = HighlightSession(.auto, "pub fn a() {}\r/*\npub fn b() {}")
        session.flush()
        #expect(session.lineTokens(2)?.runs.first?.token.kind == .comment)
        try session.applyEdit(.fromLineBytes(.init(1, 0), .init(1, 2), ""))
        session.flush()
        #expect(session.lineTokens(1)?.runs.first?.token.kind == .keyword)
        #expect(session.text == "pub fn a() {}\r\npub fn b() {}")
        #expect(session.docTokensInLines(0..<2) == Highlighter().highlight(session.text, language: .auto))
        session.reset("z\rX\nb")
        session.flush()
        let report = try session.applyEdits([
            .fromLineBytes(.init(0, 0), .init(0, 1), "a"),
            .fromLineBytes(.init(1, 0), .init(1, 1), ""),
        ])
        #expect(report.lineChanges == [.init(oldLines: 0..<2, newLines: 0..<1)])
        session.flush()
        #expect(session.text == "a\r\nb" && session.byteLen == 4)
    }

    @Test func longMalformedLinesMakeBoundedProgress() throws {
        let cases = [
            String(repeating: "#[", count: 50_000),
            String(repeating: String(repeating: "#[", count: 200) + "]", count: 250),
            String(repeating: "r#\"\" ", count: 20_000),
            String(repeating: "r#\"", count: 33_333),
            "'" + String(repeating: "\\'", count: 50_000),
            String(repeating: "'a \\'b ", count: 14_000) + "'x'",
        ]
        for text in cases {
            let size = text.utf8.count
            #expect(size >= 98_000)
            let full = Highlighter().highlight(text, language: .auto)
            #expect(!full.isEmpty)
            var session = HighlightSession(.auto, text, config: .init(maxLineBytes: nil))
            var steps = 0
            while session.isPending {
                let result = session.step(0..<1, budget: .bytes(2_048))
                #expect(result.bytesProcessed <= 2_048 + 520)
                steps += 1
                try #require(steps <= size / 1_024 + 8)
            }
            #expect(steps >= 40)
            #expect(session.docTokensInLines(0..<1) == full)
            #if DEBUG
            for budget in [Int.max, 2_048] {
                var scanner = AutoScanner(Array(text.utf8), initial: .normal)
                while scanner.offset < size { scanner.scan(maxBytes: budget) }
                #expect(scanner.scanOperations <= 6 * size)
            }
            #endif
        }
    }
}
