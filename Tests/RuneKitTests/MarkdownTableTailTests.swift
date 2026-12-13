import Testing
@testable import RuneKit

@Suite("Incremental GFM tables")
struct MarkdownTableTailTests {
    @Test func trimmingAnEditedTableReleasesUnusedRowCapacity() throws {
        var table = MarkdownTableAST(rows: Array(repeating: [], count: 256))
        let original = try #require(MarkdownMemoMeta.tableMeta(table).table)
        let capacity = original.rows.capacity
        let first = try #require(original.rows.first?.digest)
        table.rows.removeSubrange(1...)
        let edited = MarkdownMemoMeta.tableMeta(table, previous: original, settled: 1, shrink: true)
        let rows = try #require(edited.table?.rows)
        #expect(rows.count == 1 && rows.first?.digest == first)
        #expect(rows.capacity < capacity)
    }

    @Test func delimiterRequiresRealCellsAndAtMostThreeLeadingSpaces() {
        for (line, count) in [("|---|---|", 2), ("   | :--- | :---: | ---: |   ", 3), ("---|---", 2),
                              ("|---|", 1), ("---|", 1), ("|---", 1), ("|---|---|\r", 2)] {
            #expect(MarkdownTableTail.delimiterColumns(line) == count)
        }
        for line in ["    |---|---|", "\t|---|---|", "---", "|---||", "||---|", "|:|:|", "|::--|", "|:-:-|", "|---|x|"] {
            #expect(MarkdownTableTail.delimiterColumns(line) == nil)
        }
    }

    private func compare(_ cache: MarkdownDocCache, _ text: String, streaming: Bool, dialect: MarkdownDialect = .init()) -> Bool {
        let result = cache.cachedWithMeta(text, dialect: dialect, streaming: streaming)
        let target = streaming ? MarkdownTailStream.parseStreaming(text, dialect: dialect)
                               : MarkdownParser.parseDocument(text, dialect: dialect)
        guard result.doc == target else {
            let fields = [result.doc.blocks != target.blocks ? "blocks" : "", result.doc.maps != target.maps ? "maps" : "",
                          result.doc.cuts != target.cuts ? "cuts" : "", result.doc.blockStarts != target.blockStarts ? "starts" : ""]
            Issue.record("Incremental mismatch \(fields), stream=\(streaming), source=\(text.debugDescription)")
            return false
        }
        let fresh = MarkdownMemoMeta.precomputeBlocks(target.blocks, maps: target.maps)
        guard result.meta.count == fresh.count else { Issue.record("Unexpected metadata size"); return false }
        for (saved, rebuilt) in zip(result.meta, fresh) {
            guard saved.digest == rebuilt.digest, saved.flags == rebuilt.flags,
                  saved.dir == rebuilt.dir, saved.links == rebuilt.links,
                  saved.table?.head.digest == rebuilt.table?.head.digest,
                  saved.table?.rows.map(\.digest) == rebuilt.table?.rows.map(\.digest) else {
                Issue.record("Metadata differs at \(text.debugDescription)")
                return false
            }
        }
        if dialect == .init() {
            let stored = cache.cachedChildBytes(text, streaming: streaming)
            let actual = MarkdownCacheBytes.suffix(result.doc, result.meta, blockIndex: 0, sourceIndex: 0)
            guard stored == actual else { Issue.record("Byte accounting \(String(describing: stored)) vs \(actual)"); return false }
        }
        return true
    }

    private func comparePrefixes(_ text: String, dialect: MarkdownDialect = .init()) {
        let cache = MarkdownDocCache()
        for end in text.unicodeScalars.indices {
            let next = text.unicodeScalars.index(after: end)
            let prefix = String(text.unicodeScalars[..<next])
            for streaming in [false, true] {
                guard compare(cache, prefix, streaming: streaming, dialect: dialect) else { return }
            }
        }
    }

    @Test func eachScalarMatchesColdParserForRowsAndTableExits() {
        let samples = [
            // Escaped pipes, inline code with escaped and unescaped pipes, unclosed ticks, links, bold/em.
            "| A | B | C |\n|:---|:---:|---:|\n| `a\\|b` | **bold** | [x](https://e.test) |\n| `unclosed |   |   |\n|   |   |   |\n| 1 | 2 | 3 | 4 | 5 |\n| only-one |\n",
            // Unescaped pipe inside backticks + empty trailing line + resume.
            "| H1 | H2 |\n|---|---|\n| `a|b` |\n|   |\n| ok | done |\n",
            // Unclosed link dest in settled cell followed by empty row then normal row.
            "| H1 | H2 |\n|---|---|\n| [bad](url |\n|   |\n| good | row |\n",
            // 1-column table and pipeless-edge table.
            "| Only |\n|---|\n| row 1 |\n| **row 2** |\n\nAfter single-col.\n",
            "H1 | H2\n---|---\n1 | 2\n3 | 4\n\nNext para.\n",
            // Trailing blank line ending table, followed by a second table.
            "| A | B |\n|---|---|\n| 1 | 2 |\n\n| C | D |\n|:---|---:|\n| 3 | 4 |\n",
            // Table ended directly (no blank line) by rule, heading, fence, quote, list, and HTML.
            "| A | B |\n|---|---|\n| 1 | 2 |\n---\n| not | table |\n",
            "| A | B |\n|---|---|\n| 1 | 2 |\n# Heading\nBody\n",
            "| A | B |\n|---|---|\n| 1 | 2 |\n```rust\nlet x = 1;\n```\n",
            "| A | B |\n|---|---|\n| 1 | 2 |\n> quote\n\n- [ ] task\n",
            "| A | B |\n|---|---|\n| 1 | 2 |\n<!-- html -->\nAfter.\n",
            // Trailing markers (`*`, `**`, `!`, `]`, `` ` ``) at start of new rows.
            "| A | B |\n|---|---|\n| 1 | 2 |\n**bold** | *em*\n| ! | [ok](https://e.test) |\n",
            // Multi-byte UTF-8 (CJK, Arabic, emoji, combining accents).
            "| الاسم | 項目 | Emoji |\n|:---|:---:|---:|\n| ملف | 日本語 `コード` | 🚀✨ café |\n| سطر | テスト | 🎉 |\n",
            "| A | B |\r\n|:---|---:|\r\n| 1 | **two** |\r\n| `three` | 4 |\r\n\r\nAfter CRLF.\r\n",
            "| A | B |\n|---|---|\n| 1 | 2 |\r| 3 | 4 |\n| 5 | 6 |\n"
        ]
        for sample in samples { comparePrefixes(sample) }
        comparePrefixes("| A | B |\n|---|---|\n| <span>hi</span> | https://example.com |\n<!-- raw -->\nNext.\n",
                        dialect: .init(autolink: false, htmlAsText: true))
    }

    @Test func settledRowPatchesAreReopenedAfterTheNextToken() {
        let cases = [
        // 1. Unclosed backtick on newline-terminated row, followed by a clean row.
        ["| H |\n|---|\n", "| `x\n", "| y |\n"],
        ["| H |\n|---|\n| s0 |\n", "| `x\n", "| y |\n"],
        // 2. Unclosed link destination on newline-terminated row, followed by a clean row.
        ["| H |\n|---|\n", "| [a](u\n", "| y |\n"],
        ["| H |\n|---|\n| s0 |\n", "| [a](u\n", "| y |\n"],
        // 3. Dropped trailing backtick at end of newline-terminated row, followed by a clean row.
        ["| A | B |\n|---|---|\n", "| a | `\n", "| b | c |\n"],
        ["| A | B |\n|---|---|\n| s0 | s1 |\n", "| a | `\n", "| b | c |\n"],
        // 4. Excess columns past table width after unclosed backtick, then empty row / blank line.
        ["| A | B |\n|---|---|\n", "| `a || ok |\n", "||\n", "| z | w |\n"],
        ["| A | B |\n|---|---|\n| s0 | s1 |\n", "| `a || ok |\n", "||\n", "| z | w |\n"],
        ["| A | B |\n|---|---|\n", "| `a || ok |\n", "\n", "After.\n"],
        ["| A | B |\n|---|---|\n| s0 | s1 |\n", "| `a || ok |\n", "\n", "After.\n"],
        // 5. Unclosed backtick + empty cell followed by excess-column-only row.
        ["| A | B |\n|---|---|\n", "| `a ||\n", "||| ok |\n", "| z | w |\n"],
        ["| A | B |\n|---|---|\n| s0 | s1 |\n", "| `a ||\n", "||| ok |\n", "| z | w |\n"],
        // 6. Double backslash before pipe (\\|) kept inside cell by pulldown-cmark, then blank / empty row.
        ["| A | B |\n|---|---|\n", "| `a\\\\|b |\n", "\n", "After.\n"],
        ["| A | B |\n|---|---|\n| s0 | s1 |\n", "| `a\\\\|b |\n", "\n", "After.\n"],
        ["| A | B |\n|---|---|\n| s0 | s1 |\n", "| `a\\\\|b |\n", "||\n", "| z | w |\n"],
        // 7a. Backslash before backtick inside code span (\` does not escape closing backtick).
        ["| A | B |\n|---|---|\n", "| `a\\` `b |\n", "\n", "After.\n"],
        ["| A | B |\n|---|---|\n| s0 | s1 |\n", "| `a\\` `b |\n", "\n", "After.\n"],
        // 7b. Backslash before `)` inside link destination (\`) still closes find(')') in close_tail).
        ["| A | B |\n|---|---|\n", "| [a](b\\) `c ) |\n", "\n", "After.\n"],
        ["| A | B |\n|---|---|\n| s0 | s1 |\n", "| [a](b\\) `c ) |\n", "\n", "After.\n"],
        // 8. Unclosed backtick in the header row itself followed by lone `|` -> `||` then normal row.
        ["| a | `b |\n|---|---|\n", "|   |\n", "| ok | done |\n"],
        ["| a | `b |\n|---|---|\n", "|", "|\n", "| ok | done |\n"],
    ]
        for chunks in cases {
            var source = ""
            let cache = MarkdownDocCache()
            for chunk in chunks {
                source += chunk
                guard compare(cache, source, streaming: true) else { break }
            }
            comparePrefixes(chunks.joined())
        }
    }

    private func rows(_ count: Int) -> [String] {
        var rows = ["| ID | Feature | Code & Escapes | Link | Notes |\n", "| :--- | :---: | :--- | ---: | --- |\n"]
        for i in 0..<count {
            let content: String
            switch i % 5 {
            case 0: content = "**bold \(i)** and *italic* | `fn_\(i)()` \\| | [doc \(i)](https://example.com/\(i)) | ok"
            case 1: content = "~~old \(i)~~ | `x|y` | [site](https://example.org/\(i)) | extra | truncated"
            case 2: content = "short row"
            case 3: content = "café 日本語 🚀 | `k_\(i)` &amp; *ital* | https://auto.example/\(i) | end \(i)"
            default: content = "[nested **bold**](https://example.net/\(i)) | ``a `b` c`` | 100% | ok"
            }
            rows.append("| \(i) | " + content + " |\n")
        }
        return rows
    }

    @Test func doublingRowsAndEightByteTokensPreservesLinearParsingWork() {
        func measure(_ n: Int) -> Int {
            let cache = MarkdownDocCache()
            var text = ""
            for row in rows(n) {
                text += row
                _ = cache.streamCached(text)
            }
            #expect(cache.fullParseCount <= 3 && cache.incrementalExtendCount >= n - 5)
            #expect(cache.reparsedBytes <= text.utf8.count * 3)
            #expect(cache.scannedReferenceBytes <= text.utf8.count * 3)
            #expect(cache.hashedSourceBytes <= text.utf8.count * 3)
            #expect(compare(cache, text, streaming: true))
            return cache.reparsedBytes
        }
        func tokens(_ n: Int) -> Int {
            let cache = MarkdownDocCache()
            var text = "| Col A | Col B | Col C |\n| :--- | :---: | ---: |\n"
            for i in 0..<n { text += "| row-\(i) | **val \(i)** | `k_\(i)` |\n" }
            let bytes = Array(text.utf8)
            for start in stride(from: 0, to: bytes.count, by: 8) {
                let prefix = String(decoding: bytes.prefix(start + 8), as: UTF8.self)
                _ = cache.streamCached(prefix)
            }
            #expect(cache.fullParseCount <= 12)
            #expect(cache.reparsedBytes < text.utf8.count * 15)
            #expect(compare(cache, text, streaming: true))
            return cache.reparsedBytes
        }
        #expect(measure(200) * 10 <= measure(100) * 24)
        #expect(tokens(200) * 10 <= tokens(100) * 24)
    }

    @Test func verifiedRowsFollowedByNestedListsAndAReferenceAt64KiB() {
        let cache = MarkdownDocCache(budgetBytes: 32 << 20)
        var table = "# Metrics Table\n\n" + rows(200).joined() + "\n## Nested Lists\n\n"
        for i in 0..<40 {
            table += "- Outer item \(i)\n  - Child \(i).1 with **bold** and `code`\n"
            table += "    - Grandchild \(i).1.a\n    - Grandchild \(i).1.b\n"
        }
        var source = AppendableSource(sourceID: 120)
        let bytes = Array(table.utf8)
        var start = 0
        var parsed = MarkdownParsedDoc()
        while start < bytes.count {
            var end = min(start + 128, bytes.count)
            while end < bytes.count && bytes[end] & 0xc0 == 0x80 { end += 1 }
            source.append(String(decoding: bytes[start..<end], as: UTF8.self))
            parsed = cache.streamCached(source.asStr(), key: source.streamKey())
            if start / 128 % 32 == 0 || end == bytes.count {
                let matches = parsed == MarkdownTailStream.parseStreaming(source.asStr(), autolink: true)
                #expect(matches, "verified prefix at \(end)")
            }
            start = end
        }
        if case let .table(value) = parsed.blocks[1] { #expect(value.rows.count == 200) }
        else { Issue.record("Missing metrics table") }
        #expect(cache.scannedReferenceBytes <= 2 * bytes.count)
        #expect(cache.hashedSourceBytes == 0 && cache.sourceCopiedBytes == 0)

        source = AppendableSource(sourceID: 121, initial: "See [foo] for details.\n\n")
        var i = 0
        while source.len < 64 * 1024 {
            source.append("Paragraph \(i): ordinary streaming prose with `inline_\(i)` and **weight**.\n\n")
            _ = cache.streamCached(source.asStr(), key: source.streamKey())
            i += 1
        }
        #expect(cache.hashedSourceBytes == 0 && cache.sourceCopiedBytes == 0)
        source.append("[foo]: https://example.com/late\n")
        let late = cache.streamCached(source.asStr(), key: source.streamKey())
        if case let .para(inline) = late.blocks.first { #expect(inline.links.map(\.url) == ["https://example.com/late"]) }
        else { Issue.record("Missing introductory link") }
    }

    @Test func lateDefinitionsAndNestedContainersDoNotReuseAStaleTable() {
        for sample in [
            "| [a] | B |\n|---|---|\n| [a] | 2 |\n| 3 | 4 |\n\n[a]: https://example.com/after-blank\n",
            "| [a] | B |\n|---|---|\n| [a] | 2 |\n| 3 | 4 |\n[a]: https://example.com/immediate\n",
            "| [a] | B |\n|---|---|\n| [a] | 2 |\n\n[a]:\nhttps://example.com/multiline\n",
            "| [a] | B |\n|---|---|\n| `unclosed | 2 |\n---\n[a]: https://example.com/after-rule\n",
            "> | A | B |\n> |---|---|\n> | 1 | **2** |\n> | 3 | 4 |\n",
            "- item\n\n  | A | B |\n  |---|---|\n  | 1 | `2` |\n  | 3 | 4 |\n"
        ] {
            comparePrefixes(sample)
            if sample.contains("after-") || sample.contains("multiline") {
                let parsed = MarkdownParser.parseDocument(sample)
                if case let .table(table) = parsed.blocks.first { #expect(table.head.first?.links.count == 1) }
                else { Issue.record("Missing table") }
            }
        }
    }
}
