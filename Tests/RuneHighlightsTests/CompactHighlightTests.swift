import Testing
@testable import RuneHighlights

@Suite("Packed read-only lexer snapshots")
struct CompactHighlightTests {
    @Test func preservesTokensPositionsAndStamp() throws {
        var source = "/* block\r\n   comment ✓ */\r\nfn main() {\n\n    let s = \"é日🎉\";\r\n    let raw = r#\"a\nb\"#;\r    // tail\n}\n"
        for i in 0..<40 { source += "let v_\(i) = compute(alpha_\(i), \"é🎉\") + \(i);\n" }
        for language in [Language.plain, .msl, .auto] {
            var other = HighlightSession(language, source)
            other.flush()
            #expect(other.freezeIfReady() == false && !other.isCompact)
        }
        var session = HighlightSession(.rust, source)
        #expect(session.freezeIfReady() == false)
        session.flush()
        let live = session
        try #require(session.freezeIfReady() == true)
        #expect(session.memoryBytes * 5 < live.memoryBytes)
        #expect(session.isCompact && !session.isPending)
        #expect(session.freezeIfReady() == false)
        #expect(session.stamp == live.stamp)
        #expect(session.text.utf8.elementsEqual(source.utf8))
        #expect(session.byteLen == live.byteLen)
        let all = 0..<session.lineCount
        #expect(session.docTokensInLines(all) == live.docTokensInLines(all))
        for i in all {
            #expect(session.lineText(i) == live.lineText(i))
            #expect(session.lineTokens(i) == live.lineTokens(i))
            #expect(session.lineEnding(i) == live.lineEnding(i))
            #expect(session.lineByteOffset(i) == live.lineByteOffset(i))
            #expect(session.lineByteLen(i) == live.lineByteLen(i))
            #expect(session.lineUTF16Len(i) == live.lineUTF16Len(i))
        }
        #expect(session.step(all).linesProcessed == 0)
        #expect(session.compact() == false && session.compactIfBloated() == false)
        session.setLang(.typescript)
        #expect(!session.isCompact && session.isPending)
        session.flush()
        #expect(session.freezeIfReady() == true)
        session.evict()
        #expect(!session.isCompact && session.memoryBytes == 0)
    }

    @Test func invalidAndNoOpEditsStayCompact() throws {
        let source = "let a = \"é🎉\";\r\nlet b = 2;\r\nlet c = 3;\r\nlet d = 4;\r\nlet e = 5;\r\n"
        var session = HighlightSession(.rust, source)
        session.flush()
        let live = session
        try #require(session.freezeIfReady() == true)
        let frozen = session
        let byte = "let a = \"é".utf8.count
        let unit = try session.utf8ToUTF16(.init(0, byte)).unit
        let invalid: [(SessionEdit, EditError)] = [
            (.fromLineBytes(.init(99, 0), .init(99, 0), "x"), .lineOutOfBounds(line: 99, lineCount: 6)),
            (.fromLineBytes(.init(1, 99), .init(1, 99), "x"), .columnOutOfBounds(line: 1, column: 99, lineLen: 10)),
            (.fromLineBytes(.init(0, byte + 1), .init(0, byte + 1), "x"), .invalidCharBoundary(offset: byte + 1)),
            (.fromUTF16(.init(0, unit + 1), .init(0, unit + 1), "x"), .splitsSurrogatePair(line: 0, unit: unit + 1)),
            (.fromLineBytes(.init(1, 5), .init(1, 2), "x"), .invertedRange),
        ]
        for (edit, error) in invalid {
            #expect(throws: error) { try session.applyEdit(edit) }
        }
        #expect(throws: EditError.overlappingEdits) {
            try session.applyEdits([
                .fromLineBytes(.init(1, 0), .init(1, 4), "x"),
                .fromLineBytes(.init(1, 3), .init(1, 5), "y"),
            ])
        }
        let mid = try #require(session.lineByteLen(0)) + 1
        let unchanged = [
            try session.applyEdits([]),
            try session.applyEdit(.fromLineBytes(.init(0, 0), .init(0, 0), "")),
            try session.applyEdit(.fromLineBytes(.init(1, 0), .init(1, 3), "let")),
            try session.applyByteEdit(mid..<mid, ""),
        ]
        for report in unchanged { #expect(!report.changed && !report.pending && report.revision == 0) }
        #expect(session.isCompact && session.memoryBytes == frozen.memoryBytes)
        let edit = try session.applyEdit(.fromLineBytes(.init(2, 4), .init(2, 5), "cc"))
        #expect(edit.changed && edit.revision == 1 && edit.nextPendingLine == 2)
        #expect(!session.isCompact)
        #expect(session.lineTokens(2)?.runs.isEmpty == true)
        for i in [0, 1, 3, 4] {
            #expect(session.lineTokens(i)?.runs == live.lineTokens(i)?.runs)
            #expect(session.lineStatus(i) == (i < 2 ? .ready : .pending))
        }
        session.flush()
        #expect(session.docTokensInLines(0..<6) == Highlighter().highlight(session.text, language: .rust))
        #expect(session.freezeIfReady() == true)
        #expect(frozen.isCompact && frozen.text == source)
    }

    @Test func editRehydratesMultilineState() throws {
        let source = "/*\r\nlet alpha = \"é🎉\";\r\n*/\r\nfn tail() -> i32 { 1 }\r\n"
        var session = HighlightSession(.rust, source)
        session.flush()
        try #require(session.freezeIfReady() == true)
        try session.applyByteEdit(0..<2, "//")
        #expect(!session.isCompact && session.revision == 1)
        session.flush()
        #expect(session.text == "//" + source.dropFirst(2))
        #expect(session.docTokensInLines(0..<5) == Highlighter().highlight(session.text, language: .rust))
        try session.applyEdit(.fromUTF16(.init(1, 4), .init(1, 9), "beta"))
        session.flush()
        #expect(session.docTokensInLines(0..<5) == Highlighter().highlight(session.text, language: .rust))
        #expect(session.freezeIfReady() == true)
    }

    @Test func preservesLongRunsWhenLimitChanges() throws {
        let first = "let s = \"" + String(repeating: "a", count: 68_000) + "\"; let tail = 42;"
        let source = first + "\nfn after() -> u32 { 7 }\n"
        var session = HighlightSession(.rust, source)
        session.flush()
        try #require(session.freezeIfReady() == true)
        #expect(session.lineStatus(0) == .plain)
        #expect(session.lineStatus(1) == .ready)
        #expect(session.lineByteLen(0) == first.utf8.count)
        #expect(session.lineByteOffset(1) == first.utf8.count + 1)
        session.config.maxLineBytes = nil
        #expect(session.lineStatus(0) == .ready)
        let last = try #require(session.lineTokens(0)?.runs.last)
        #expect(last.utf8Range.upperBound > Int(UInt16.max))
        #expect(session.docTokensInLines(0..<3) == Highlighter().highlight(source, language: .rust))
    }

    @Test func edgeDocumentsAndOffsetLimit() throws {
        for source in ["", "\r", "let x = 1;\r\n", "let a = 1;\r\nlet b = 2;"] {
            var session = HighlightSession(.rust, source)
            session.flush()
            let live = session
            try #require(session.freezeIfReady() == true)
            #expect(session.text == source)
            #expect(session.docTokensInLines(0..<session.lineCount) == live.docTokensInLines(0..<live.lineCount))
            for i in 0..<session.lineCount {
                #expect(session.lineTokens(i) == live.lineTokens(i))
                #expect(session.lineText(i) == live.lineText(i))
                #expect(session.lineEnding(i) == live.lineEnding(i))
                #expect(session.lineByteOffset(i) == live.lineByteOffset(i))
            }
        }
        #expect(CompactDocument.canPack(lineBytes: 0x00ff_ffff))
        #expect(!CompactDocument.canPack(lineBytes: 0x0100_0000))
    }

    @Test func fullPackedBoundary() throws {
        for size in [0x00ff_ffff, 0x0100_0000] {
            // A single line-comment token exercises the actual encoded end.
            let text = "//" + String(repeating: "a", count: size - 2)
            var session = HighlightSession(.rust, text, config: .init(maxLineBytes: nil))
            session.flush()
            let didFreeze = session.freezeIfReady()
            #expect(didFreeze == (size < 0x0100_0000))
            #expect(session.freezeIfReady() == false)
            let span = try #require(session.lineTokens(0)?.runs.last)
            #expect(span.utf8Range.upperBound == size)
        }
    }
}
