import Testing
@testable import RuneHighlights

@Suite("Revisioned incremental syntax highlighting")
struct HighlightSessionTests {
    @Test func wholeDocumentParity() throws {
        let lexer = Highlighter()
        let sample = "/* a\nb */\n\"x\ny\"\nfoo = 123 # comment\r\nbar = 456\r\n"
        for language in Language.all where language != .msl {
            var session = HighlightSession(language, sample)
            session.flush()
            #expect(session.phase == .ready)
            #expect(session.text.utf8.elementsEqual(sample.utf8))
            #expect(session.docTokensInLines(0..<session.lineCount) == lexer.highlight(sample, language: language),
                    "Language \(language.name)")
        }
        #expect(lexer.heapBytes > 0)
        lexer.shrinkIdle()
        #expect(lexer.heapBytes == 0)
        let metal = "kernel void f() { int x = 2; }"
        #expect(HighlightSession(.msl, metal).docTokensInLines(0..<1) == lexer.highlight(metal, language: .msl))
    }

    @Test func viewportStopsThenConverges() throws {
        let source = (0..<200).map { "let var_\($0) = \($0);\n" }.joined()
        var session = HighlightSession(.rust, source)
        let first = session.step(0..<20, budget: .lines(100))
        #expect(first.viewportReady && first.pending)
        #expect(first.nextPendingLine == 20)
        #expect(first.settledLines == 0..<20)
        #expect(session.step(0..<20, budget: .lines(50)).nextPendingLine == 70)
        session.flush()
        let snapshot = session
        let report = try session.applyEdits([
            .fromLineBytes(.init(150, 4), .init(150, 7), "foo"),
            .fromLineBytes(.init(2, 4), .init(2, 7), "bar"),
        ])
        #expect(report.lineChanges == [
            .init(oldLines: 2..<3, newLines: 2..<3), .init(oldLines: 150..<151, newLines: 150..<151)
        ])
        #expect(report.revision == 1 && report.nextPendingLine == 2)
        #expect(session.lineTokens(2)?.runs.isEmpty == true)
        #expect(session.lineTokens(100)?.runs.isEmpty == false)
        #expect(session.lineStatus(100) == .pending)
        let one = session.step(2..<3, budget: .lines(1))
        #expect(one.linesProcessed == 1 && one.nextPendingLine == 150)
        #expect(session.lineStatus(100) == .ready)
        #expect(session.flush().linesProcessed == 1)
        #expect(snapshot.text == source)
        #expect(snapshot.revision == 0)
        #expect(session.docTokensInLines(0..<201) == Highlighter().highlight(session.text, language: .rust))
    }

    @Test func editsAndUTFUnits() throws {
        var session = HighlightSession(.swift, "🎉e\u{301}汉\n")
        let original = session.text
        #expect(try session.utf8ToUTF16(.init(0, 4)) == .init(0, 2))
        #expect(try session.utf16ToUTF8(.init(0, 3)) == .init(0, 5))
        #expect(try session.utf8ToUTF16(.init(0, 5)) == .init(0, 3))
        #expect(throws: EditError.splitsSurrogatePair(line: 0, unit: 1)) {
            try session.utf16ToUTF8(.init(0, 1))
        }
        #expect(throws: EditError.invalidCharBoundary(offset: 2)) {
            try session.applyByteEdit(2..<3, "x")
        }
        #expect(throws: EditError.overlappingEdits) {
            try session.applyEdits([.fromUTF16(.init(0, 0), .init(0, 2), "a"),
                                    .fromLineBytes(.init(0, 0), .init(0, 5), "b")])
        }
        #expect(session.revision == 0 && session.text == original)
        let noop = try session.applyByteEdit(0..<4, "🎉")
        #expect(!noop.changed && session.revision == 0)
        let report = try session.applyEdits([.fromUTF16(.init(0, 0), .init(0, 2), "let "),
                                             .fromLineBytes(.init(0, 7), .init(0, 10), " = 2")])
        #expect(report.lineChanges.count == 1)
        #expect(session.text.utf8.elementsEqual("let e\u{301} = 2\n".utf8))
    }

    @Test func preserveAndJoinTerminators() throws {
        let cases: [(String, Range<Int>, String, String, [LineEnding])] = [
            ("a\rb", 2..<2, "\n", "a\r\nb", [.crlf, .none]),
            ("a\nb", 1..<1, "\r", "a\r\nb", [.crlf, .none]),
            ("a\rX\nb", 2..<3, "", "a\r\nb", [.crlf, .none]),
            ("a\r\nb", 2..<2, "X", "a\rX\nb", [.cr, .lf, .none]),
            ("a\r\nb", 2..<3, "", "a\rb", [.cr, .none]),
        ]
        for language: Language in [.rust, .plain] {
            for (before, range, replacement, after, endings) in cases {
                var session = HighlightSession(language, before)
                try session.applyByteEdit(range, replacement)
                session.flush()
                #expect(session.text.utf8.elementsEqual(after.utf8))
                #expect(session.lineCount == endings.count)
                #expect((0..<session.lineCount).compactMap { session.lineEnding($0) } == endings)
                var fresh = HighlightSession(language, after)
                fresh.flush()
                #expect(fresh.docTokensInLines(0..<endings.count) == session.docTokensInLines(0..<endings.count))
            }
        }
    }

    @Test func longLinePreemptionAndCutoff() {
        let line = "int x = " + String(repeating: "1 + ", count: 2_000) + "0;\n"
        var lexer = HighlightSession(.c, line)
        let first = lexer.step(0..<1, budget: .bytes(2_048))
        #expect(first.bytesProcessed == 2_048)
        #expect(lexer.phase == .pending(nextLine: 0, midLine: true))
        #expect(first.bytesProcessed + lexer.flushThrough(1).bytesProcessed == line.utf8.count)
        #expect(lexer.docTokensInLines(0..<1) == Highlighter().highlight(line, language: .c))
        var limited = HighlightSession(.c, "/* enough to exceed the limit\ncolor\n*/\n", config: .init(maxLineBytes: 8))
        limited.flush()
        #expect(limited.lineStatus(0) == .plain)
        #expect(limited.lineTokens(0)?.runs == [])
        #expect(limited.lineTokens(1)?.runs.first?.token.kind == .comment)
        limited.setConfig(.init(maxLineBytes: nil))
        #expect(limited.lineStatus(0) == .ready)
    }

    @Test func lifecycleAndMemory() throws {
        var session = HighlightSession(.plain, "one\r\ntwo\n")
        #expect(session.lineCount == 3 && session.memoryBytes < 4_096)
        #expect(session.lineByteOffset(1) == 5)
        session.evict()
        #expect(session.isEvicted && session.memoryBytes == 0)
        #expect(!session.step(0..<1).viewportReady)
        #expect(throws: EditError.evicted) { try session.applyByteEdit(0..<0, "x") }
        session.resetWithLang(.rust, "fn test() {}")
        #expect(session.stamp.revision == 2 && session.stamp.lexerDigest.count == 64)
        session.flush()
        session.setLang(.plain)
        #expect(session.text == "fn test() {}" && session.lineStatus(0) == .plain)
        #expect(session.revision == 3)
    }
}
