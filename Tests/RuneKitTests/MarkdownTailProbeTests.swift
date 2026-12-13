import Testing
@testable import RuneKit

@Suite("Streaming Markdown block probe")
struct MarkdownTailProbeTests {
    private let samples = [
        "Plain prose without any special markers at all.",
        "Open **bold**, _italic_, ~~strike~~, `inline code`, and `` a`b ``.",
        "Link [the **docs**](https://example.com/a_b \"Title\") and ![alt](img.png).",
        "[ref]: https://example.com\n\nSee [ref] and **open bold",
        "| Col A | Col B |\n|---|---|\n| `code` | **bold** |",
        "| a | *\n",
        "| File | Change",
        "| a \\| b | **c",
        "مرحبا `abc` و **نص عربي** و `مرحبا` هنا",
        "```rust\nlet x = a * b;\n// | not a table\n```",
        "<div>html</div>\n\nTrailing **open",
        "- item one\n- [x] done\n- item **two",
        "> quote with [partial link](https://ex",
        "- [x] task **one**\r\n- [ ] next *open",
        "    indented _word\n\n# Head `fragment",
        "| a | b |\r\n|---|---|\r\n| c | **d",
        "| a | b |\n\n",
        "| a | b |\n|---|---|\n\n#",
        "| a | b |\n|---|---|\n\n<!-- ignore -->",
        "a | b\n|---|---|\n\n<span></span>",
        "![a](image.png)\n| a | b |",
        "| a \\\\| b |",
        "A preceding image ![alt](https://image.test/) after **open",
        "A quote\n> $$\n> x ** y\n> $$\n> **math",
        "Left [text]\n\n[text]: <doc/123>\n",
        "# Head with _chip_\n\n~~~foo\n*open",
        "[caption](#link)\n\n* item\n  * subitem **pending",
        "A 🌍 family 👨‍👩‍👧‍👦 e\u{301} **open"
    ]

    private func compare(_ source: String, _ dialect: MarkdownDialect) throws {
        let raw = MarkdownParser.documentWithTail(source, dialect: dialect)
        let baseline = MarkdownTailProbe(raw)
        let probe = MarkdownParser.probeTail(source, dialect: dialect)
        try #require(probe.tail == baseline.tail, "Mismatch for \(source.debugDescription)")
        try #require(probe.hasReferences == baseline.hasReferences, "Reference mismatch for \(source.debugDescription)")
        try #require(probe.columns == baseline.columns, "Column count mismatch for \(source.debugDescription)")
        if let doc = probe.prepared { #expect(doc == raw.0) }
        let reference = MarkdownTailStream.stabilized(source, dialect: dialect, prepared: baseline)
        let actual = MarkdownTailStream.stabilized(source, dialect: dialect)
        try #require(reference.doc == actual.doc, "Streaming AST mismatch for \(source.debugDescription)")
        #expect(reference.hasReferences == actual.hasReferences)
        #expect(reference.patchStart == actual.patchStart)
    }

    @Test(arguments: [false, true])
    func everyScalarPrefixMatchesFullDocumentProbe(htmlAsText: Bool) throws {
        let dialect = MarkdownDialect(htmlAsText: htmlAsText)
        for text in samples {
            for index in text.unicodeScalars.indices {
                try compare(String(text.unicodeScalars[..<index]), dialect)
            }
            try compare(text, dialect)
        }
    }

    @Test func aPatchedTailBuildsOneSyntaxTreeAndDeepFallbackReusesItsDocument() throws {
        func observed(_ text: String) -> [Int] {
            var parsed: [Int] = []
            _ = MarkdownTailStream.stabilized(text, dialect: .init()) { view, dialect in
                parsed.append(view.utf8.count)
                return MarkdownParser.documentWithTail(view, dialect: dialect)
            }
            return parsed
        }
        let plain = "Just enough prose\nwithout special characters."
        #expect(!MarkdownTailProbe.mayNeedPatch(plain))
        #expect(observed(plain) == [plain.utf8.count])
        #expect(observed("Hello **world") == ["Hello **world**".utf8.count])
        let deep = String(repeating: "> ", count: 260) + "deep *closed* text"
        #expect(observed(deep) == [deep.utf8.count])
        #expect(MarkdownParser.probeTail(deep, dialect: .init()).prepared != nil)
        try compare(deep, .init())
        let huge = String(repeating: "a", count: MarkdownStreamScratch.limit + 1024) + " **open"
        let large = MarkdownTailStream.stabilized(huge, dialect: .init())
        #expect(large.patchStart != nil)
        #expect(!large.doc.blocks.isEmpty)
        #expect(MarkdownStreamScratch.shared.reserved <= MarkdownStreamScratch.limit)
    }

    @Test func joinBufferHandlesNestedCallsAndIgnoresOversizedInputs() {
        let buffer = MarkdownStreamScratch()
        buffer.withJoined("hello", "**") { view in
            #expect(view == "hello**")
            buffer.withJoined("second", "|") { #expect($0 == "second|") }
            #expect(view == "hello**")
        }
        let size = buffer.reserved
        buffer.withJoined(String(repeating: "z", count: MarkdownStreamScratch.limit), "x") {
            #expect($0.utf8.count == MarkdownStreamScratch.limit + 1)
        }
        #expect(buffer.reserved == size)
    }
}
