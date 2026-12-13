import Testing
@testable import RuneKit

@Suite("Markdown reference scan")
struct MarkdownReferenceScanTests {
    @Test func codeContainersInvalidLabelsAndMalformedDestinations() {
        for fixture in Self.invalid { Self.check(fixture, expected: false) }
        Self.check("[" + String(repeating: "x", count: 1_000) + "]: /url", expected: false)
        Self.check("[" + String(repeating: "😀", count: 1_000) + "]: /url", expected: false)
    }

    @Test func validLabelsDestinationsAndInterruptions() {
        for fixture in Self.valid { Self.check(fixture, expected: true) }
        Self.check("[" + String(repeating: "x", count: 999) + "]: /url", expected: true)
        Self.check("[" + String(repeating: "😀", count: 999) + "]: /url", expected: true)
    }

    static func check(_ test: String, expected: Bool) {
        var bulk = MarkdownReferenceScan()
        let result = bulk.scan(test.utf8)
        var split = MarkdownReferenceScan()
        var completed = false
        var candidate = false
        for byte in test.utf8 {
            let part = split.scan(CollectionOfOne(byte))
            completed = completed || part.completed
            candidate = part.candidate
        }
        #expect(result.mayDefine == expected, "bulk recognition of \(test.debugDescription)")
        #expect(completed == result.completed, "split recognition of \(test.debugDescription)")
        #expect(candidate == result.candidate, "split candidate of \(test.debugDescription)")
        #expect(split.inFence == bulk.inFence)
    }

    static let invalid = [
        // Fenced backtick and tilde code blocks with `]:` and column-0 ref-like lines.
        "```rust\nmatch x { [a]: 1, [b, c]: 2 }\n[foo]: https://example.com\n```\n",
        "```ts\nconst m = { [key]: value };\n[key]: value\n```\n",
        "```python\nd[k]: int = 1\n[x]: /y\n```\n",
        "~~~yaml\n[ERROR]: something\n[foo]: https://example.com\n~~~\n",
        "   ```json\n{\"a\": [1], \"b\": \"[c]: d\"}\n   ```\n",
        // Longer outer fence containing shorter inner fences.
        "````md\n```\n[foo]: https://example.com\n```\n````\n",
        // Tilde fence containing backtick fence and backtick in info string.
        "~~~md`info\n```\n[foo]: https://example.com\n~~~\n",
        // Closing fence invalidated by trailing text or 4-space indentation.
        "```\n[a]: /url\n``` not-a-closer\n[b]: /url\n```\n",
        "```\n[a]: /url\n    ```\n[b]: /url\n```\n",
        // Fences inside blockquotes and lists.
        "> ```ts\n> [foo]: https://example.com\n> ```\n",
        "> > ~~~\n> > [foo]: https://example.com\n> > ~~~\n",
        "- ```rust\n  [foo]: https://example.com\n  ```\n",
        // Mid-line prose and bracket expressions.
        "see array[i]: value\n",
        "foo[bar]: baz\n",
        "match x { [a]: 1 }\n",
        "{\"a\": [1]}\n",
        "[a] [b]: https://example.com\n",
        "-[foo]: https://example.com\n",
        "1.[foo]: https://example.com\n",
        // Inline backtick code spans (single-line and multi-line).
        "`[foo]: https://example.com`\n",
        "``[foo]: https://example.com``\n",
        "```[foo]: https://example.com```\n",
        "Look at `multi-line\n[foo]: https://example.com`\n",
        "Look at ``code `still` open\n[foo]: https://example.com``\n",
        // 4-space and tab indented code blocks.
        "    [foo]: https://example.com\n",
        "\t[foo]: https://example.com\n",
        "  \t[foo]: https://example.com\n",
        ">     [foo]: https://example.com\n",
        "   >\t\t[foo]: https://example.com\n",
        "-     [foo]: https://example.com\n",
        "- item\n\n      [foo]: https://example.com\n",
        "100. item\n\n    [foo]: https://example.com\n",
        // Invalid labels, missing destinations, and non-definition log lines.
        "[]: https://example.com\n",
        "[   ]: https://example.com\n",
        "[   \n   ]: https://example.com\n",
        "[a[b]: https://example.com\n",
        "[foo\\]: https://example.com\n",
        "[foo\n\nbar]: https://example.com\n",
        "[ERROR]: failed to connect to server\n",
        "[INFO]: listening on port 8080\n",
        "[foo]:\n",
        "[foo]:   ",
        "[foo]:\n\nhttps://example.com\n",
        "[foo]:\r\n\r\nhttps://example.com\r\n",
        "[foo]: <unclosed",
        "[foo]: <unclosed\n",
        "[foo]: <a<b\n",
        "[foo]: <url>extra\n",
        // Label or inline code interrupted by a fenced code block or setext underline.
        "[foo\n```rust\nbar]: https://example.com\n```\n",
        "[unclosed\n===\nbar]: https://example.com\n",
        "Look at `x\n```rust\n[foo]: https://example.com\n```\n",
        "Look at `x\n~~~\n[foo]: https://example.com\n~~~\n",
        // Blockquote exit resets list indent; 4+ spaces past list inside quote stays indented code.
        "> - item\n\n    [code]: https://example.com\n",
        "> - item\n>\n>       [code]: https://example.com\n",
        // Multi-line inline code inside matching blockquote still masks `]:`.
        "> Look at `multi-line\n> [foo]: https://example.com`\n",
    ]

    static let valid = [
        "[foo]: https://example.com",
        "[foo]: https://example.com\n",
        " [foo]: /url",
        "  [foo]: /url",
        "   [foo]: /url\n",
        "> [foo]: /url\n",
        ">[foo]: /url\n",
        "   >   [foo]: /url\n",
        "> > [foo]: /url\n",
        ">\t[foo]: /url\n",
        "  >\t[foo]: /url\n",
        "- [foo]: /url\n",
        "* [foo]: /url\n",
        "+ [foo]: /url\n",
        "-    [foo]: /url\n",
        "1. [foo]: /url\n",
        "1) [foo]: /url\n",
        "100. item\n\n     [foo]: /url\n",
        "- item\n\n    [foo]: /url\n",
        "[foo\nbar]: /url\n",
        "[foo\n    bar]: /url\n",
        "> [foo\n> bar]: /url\n",
        "[foo\n`bar`]: /url\n",
        "[foo]:\n/url\n",
        "[foo]:\n/url",
        "> [foo]:\n> /url\n",
        "[foo]:\r\n/url\r\n",
        "[foo]: <>",
        "[foo]: <a b>\n",
        "[foo]: <a\\>b>\n",
        "[foo]: /url \"title\"\n",
        "[foo]: /url 'title'\n",
        "[foo]: /url (title)\n",
        "[foo\\]]: /url\n",
        "[foo\\\\]: /url\n",
        "[foo\\[b]: /url\n",
        "[\\\n]: /url\n",
        "[`foo`]: /url\n",
        "```rust\nlet x = 1;\n```\n[foo]: /url\n",
        "~~~\n[a]: /ignored\n~~~\n\n[foo]: /url\n",
        "> ```rust\n> code\n[foo]: /url\n",
        "> ```rust\n> code\n\n[foo]: /url\n",
        "- ```rust\n  code\n[foo]: /url\n",
        "```a`b\n[foo]: /url\n",
        "# Heading `unclosed\n[foo]: /url\n",
        "Look at `unclosed\n\n[foo]: /url\n",
        "[unclosed\n===\n[real]: /url\n",
        "[unclosed\n# Heading\n[real]: /url\n",
        "[a\n2. b]: /url\n",
        "[a\\\n]: /url\n",
        "[a\\]\n]: /url\n",
        "- outer\n  - inner\n\n    [ref]: /url\n",
        "> - item\n>\n>   [ref]: /url\n",
        "> - > ```\n>\n>   [real]: /url\n",
        // Fence parity & invalid backtick fence info strings.
        "Look at ```unclosed\n```rust\nlet x = 1;\n```\n[foo]: /url\n",
        "```a```\n> [foo]: /url\n",
        // List indent across blockquotes, nested list dedent, and 2-4 space marker indent.
        "> > - ```\n> >   code\n> > [ref]: /url\n",
        "> - item\n>\n>     [ref]: /url\n",
        "100. a\n     - b\n\n     [ref]: /url\n",
        "- a\n  - b\n    - c\n\n    [ref]: /url\n",
        "-    item\n\n      [ref]: /url\n",
        // Block interruptions in InlineCodeNewline, LabelNewline, LabelLineFence, and AfterColon.
        "Look at `unclosed\n> [real]: /url\n",
        "Look at `unclosed\n- [real]: /url\n",
        "Look at `unclosed\n1. [real]: /url\n",
        "Look at `unclosed\n# Heading\n[real]: /url\n",
        "Look at `unclosed\n***\n[real]: /url\n",
        "Look at `unclosed\n===\n[real]: /url\n",
        "[not a label\n> [real]: /url\n",
        "[not a label\n- [real]: /url\n",
        "[not a label\n1. [real]: /url\n",
        "[not a label\n***\n[real]: /url\n",
        "[not a label\n___\n[real]: /url\n",
        "[foo]:\n> [bar]: /url\n",
        "[foo\n```a`b]: /url\n",
    ]

    private func links(_ doc: MarkdownParsedDoc) -> [String] {
        if case let .para(inline) = doc.blocks.first { return inline.links.map(\.url) }
        return []
    }

    @Test func splitDestinationsInvalidateEarlierLinks() {
        let cases = [
            ("Visit [foo].\n\nMiddle.\n\n", "[foo]: https://example.com\n", "https://example.com"),
            ("Visit [foo].\n\nMiddle.\n\n", "   [foo]: /indented3\n", "/indented3"),
            ("Visit [foo].\n\nMiddle.\n\n", "> [foo]: /quoted\n", "/quoted"),
            ("Visit [foo bar].\n\nMiddle.\n\n", "[foo\nbar]: /multiline\n", "/multiline"),
            ("Visit [foo\\]].\n\nMiddle.\n\n", "[foo\\]]: /escaped\n", "/escaped"),
            ("Visit [foo].\n\n100. item\n\n", "     [foo]: /ordered-list\n", "/ordered-list"),
            ("Visit [foo].\n\n```rust\nlet x = 1;\n", "```\n\n[foo]: /after-fence\n", "/after-fence"),
            ("Visit [foo].\n\n> ```rust\n> let x = 1;\n", "[foo]: /after-quote-fence\n", "/after-quote-fence"),
            ("Visit [foo].\n\nMiddle.\n\n", "[foo]: /stripped-star *", "/stripped-star"),
            ("Visit [h].\n\nMiddle.\n", "\n<div>\n```\n</div>\n\n[h]: https://html.example\n", "https://html.example"),
        ]
        for (prefix, suffix, url) in cases {
            let cache = MarkdownDocCache()
            #expect(links(cache.streamCached(prefix)).isEmpty)
            let doc = cache.streamCached(prefix + suffix)
            #expect(links(doc) == [url], "resolving \(url)")
            #expect(cache.fullParseCount == 2, "reparsed earlier links for \(url)")
        }
    }

    @Test func byteByByteRegularAndStreamingCachedDocumentsMatchColdParses() {
        let cases = [
            "See [a].\n\n```ts\nconst x = { [a]: 1 };\n[a]: /fake\n```\n\n[a]: /real\n",
            "See [m n] and `[m n]: /fake`.\n\n> [m\n> n]: /quote-ml\n",
            "See [e].\n\n~~~rust\n[e]: /in-tilde\n~~~\n\n    [e]: /indented\n\n[e]: /after\n",
            "See [s].\n\npara line\n[s]: /cannot-interrupt\n\n# Heading `open\n[s]: /after-heading\n",
            "See [log].\n\nMid.\n\n[log]: temp then invalid\n\nTail `arr[0]: v`.\n",
            "See [q].\n\n> ```\n> [q]: /in-q\n[q]: /out-q\n",
            "See [star].\n\nMid.\n\n[star]: /url *\n",
        ]
        for source in cases {
            let cache = MarkdownDocCache()
            for length in 1...source.utf8.count {
                let text = String(source.prefix(length))
                let doc = cache.docCached(text)
                let streaming = cache.streamCached(text)
                #expect(doc == MarkdownParser.parseDocument(text), "ordinary \(text.debugDescription)")
                #expect(streaming == MarkdownTailStream.parseStreaming(text, autolink: true), "stream \(text.debugDescription)")
            }
        }
    }

    @Test func hashResumesAcrossUnalignedScalarAndWordBoundaries() {
        let source = "alpha beta gamma [key]: value §e\u{301} 日本語\n\nsecond block"
        let whole = MarkdownCacheSourceKey(source)
        for split in source.unicodeScalars.indices {
            let prefix = String(source.unicodeScalars[..<split])
            var hash = MarkdownSourceHash()
            #expect(hash.finish(prefix).isPrefix(of: source))
            #expect(hash.finish(source) == whole)
        }
        #expect(!MarkdownCacheSourceKey("a1x2z").isPrefix(of: "a2x2zzz"))
        #expect(!MarkdownCacheSourceKey("é").isPrefix(of: "e\u{301}x"))
    }

    @Test func openFenceScansAndHashesOnlyAppends() {
        let cache = MarkdownDocCache()
        var source = "Intro one.\n\nIntro two.\n\n```ts\n"
        _ = cache.streamCached(source)
        for i in 0..<120 {
            source += "const row_\(i) = { [key_\(i)]: value_\(i), [k]: v };\n"
            _ = cache.streamCached(source)
        }
        source += "```\n\nSettled after fence.\n"
        let doc = cache.streamCached(source)
        #expect(cache.peek(source, streaming: true) == doc)
        #expect(cache.fullParseCount <= 3 && cache.incrementalExtendCount >= 118)
        #expect(cache.scannedReferenceBytes <= 3 * source.utf8.count)
        #expect(cache.hashedSourceBytes == source.utf8.count)
        #expect(doc == MarkdownTailStream.parseStreaming(source, autolink: true))
    }

    @Test(arguments: [UInt64?.none, 0, 1])
    func htmlBlockFenceResynchronizesAndLateLinksAvoidASecondTailParse(frame: UInt64?) {
        let cache = frame.map { value in
            MarkdownDocCache(budgetBytes: 1 << 20, frameGeneration: { value })
        } ?? MarkdownDocCache()
        let a = "See [h].\n\nMiddle.\n\n"
        let b = a + "<div>\n```\n</div>\n\nSettled para.\n\n"
        let c = b + "[h]: https://html.example\n"
        _ = cache.streamCached(a)
        _ = cache.streamCached(b)
        let parsed = cache.reparsedBytes
        #expect(links(cache.streamCached(c)) == ["https://html.example"])
        #expect(cache.reparsedBytes == parsed + c.utf8.count)
    }

    @Test func codeProseAndInvalidLogMessagesRemainIncremental() {
        let cache = MarkdownDocCache()
        let chunks = [
            "Lead paragraph.\n\nSecond intro.\n\n",
            "Mid-line prose: see array[i]: value and foo[bar]: baz.\n\n",
            "Inline code: `[foo]: https://example.com` and ``[bar]: /url``.\n\n",
            "    [indented]: https://example.com\n\n",
            "[ERROR]: failed to connect to server\n\n"
        ]
        var text = ""
        for chunk in chunks {
            text += chunk
            #expect(cache.streamCached(text) == MarkdownTailStream.parseStreaming(text, autolink: true))
        }
        #expect(cache.fullParseCount == 1 && cache.incrementalExtendCount == 4)
        let code = MarkdownInputTransform { s in
            guard let index = s.utf8.firstIndex(of: 64) else { return [] }
            let at = s.utf8.distance(from: s.startIndex, to: index)
            return [.init(at..<(at + 8), "```ts\nconst x = { [k]: v };\n```")]
        }.key(901)
        text = chunks[0]
        for chunk in ["", "@@CODE@@\n\n", "After code.\n\n"] {
            text += chunk
            _ = cache.streamCached(text, dialect: .init(), transform: code)
        }
        #expect(cache.fullParseCount == 2 && cache.incrementalExtendCount == 6)
    }

    @Test func deepLeafDistinguishesMidlineMarkersAndSplitDestinations() {
        func mayDefine(_ text: String, afterLine: Bool = false) -> Bool {
            var text = text
            return text.withUTF8 { bytes in
                let start = afterLine ? (bytes.firstIndex(of: 10) ?? -1) + 1 : 0
                return MarkdownDeepTail.mayDefine(bytes, cut: 0, from: start)
            }
        }
        let indent = String(repeating: "  ", count: 256)
        #expect(!mayDefine(indent + "foo[bar]: baz\n"))
        #expect(mayDefine(indent + "[deep]:  \n" + indent + "https://deep.test\n", afterLine: true))
        #expect(mayDefine("[" + String(repeating: "a", count: 499) + "\r\n" +
                          String(repeating: "b", count: 499) + "]: https://deep.test\r\n"))
        #expect(mayDefine("[a\n    >\n    b]: /url\n"))
        let cache = MarkdownDocCache()
        var text = "Ref [deep].\n\n"
        for depth in 0..<256 { text += String(repeating: "  ", count: depth) + "- n\n" }
        for row in 0..<70 { text += indent + "- item \(row)\n" }
        let source = text
        _ = cache.streamCached(text)
        let count = cache.reparsedBlockCount
        for line in ["- see array[i]: value\n", "- const m = { [key]: value }\n", "- `[deep]: https://fake.test`\n"] {
            text += indent + line
            #expect(links(cache.streamCached(text)).isEmpty)
        }
        #expect(cache.fullParseCount == 1)
        #expect(cache.reparsedBlockCount == count + 3)
        let split = source + indent + "- [deep]:\n"
        _ = cache.streamCached(split)
        #expect(links(cache.streamCached(split + indent + "  https://deep.test/split\n")) == ["https://deep.test/split"])
        let inline = source + indent + "- [deep]: https://deep.test/inline\n"
        #expect(links(cache.streamCached(inline)) == ["https://deep.test/inline"])
    }
}
