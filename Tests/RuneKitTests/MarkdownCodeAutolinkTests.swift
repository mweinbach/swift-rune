import Testing
@testable import RuneKit

@Suite("Markdown HTTP(S) autolinks in inline code")
struct MarkdownCodeAutolinkTests {
    private let enabled = MarkdownDialect().autolinkCode()

    private func links(_ blocks: [MarkdownDocBlock]) -> [String] {
        var urls: [String] = []
        func check(_ inline: MarkdownInline) {
            let mask = inline.spans.filter { $0.style == .link }.map { $0.start..<$0.end }
            let actual = inline.links.map { $0.start..<$0.end }
            #expect(mask == actual)
            #expect(actual == actual.sorted { $0.lowerBound < $1.lowerBound })
            let bytes = Array(inline.text.utf8)
            for r in actual {
                #expect(!r.isEmpty && r.lowerBound >= 0 && r.upperBound <= bytes.count)
                #expect(String(decoding: bytes[r], as: UTF8.self).utf8.elementsEqual(bytes[r]))
            }
            urls.append(contentsOf: inline.links.map(\.url))
        }
        for block in blocks {
            switch block {
            case let .heading(_, inline), let .para(inline): check(inline)
            case let .quote(inner): urls += links(inner)
            case let .list(_, items): for item in items { urls += links(item) }
            case let .table(table):
                for cell in table.head { check(cell) }
                for row in table.rows { for cell in row { check(cell) } }
            default: break
            }
        }
        return urls
    }

    @Test func sameStartCodeSpansUseTheLongestRangeRegardlessOfOrder() {
        let url = "https://example.org"
        let end = url.utf8.count
        let link = MarkdownLinkSpan(start: 0, end: end, url: url)
        let full = MarkdownStyleSpan(start: 0, end: end, style: .code)
        let short = MarkdownStyleSpan(start: 0, end: 4, style: .code)
        for order in [[full, short], [short, full]] {
            let spans = MarkdownCodeLinks(MarkdownInline(text: url, spans: order, links: [link]))
            #expect(spans.contains(link))
            #expect(!spans.contains(MarkdownLinkSpan(start: 0, end: end + 1, url: url)))
        }
    }

    @Test func urlsInCodeSupportQuotesBalancedDelimitersAndIPv6() {
        let cases: [(String, [String])] = [
            ("`https://github.com/anomalyco/rune/pull/6513`", ["https://github.com/anomalyco/rune/pull/6513"]),
            ("`http://localhost:3000/api`", ["http://localhost:3000/api"]),
            ("`HTTP://EXAMPLE.COM/Path`", ["HTTP://EXAMPLE.COM/Path"]),
            ("`curl -fsSL https://opencode.ai/install | bash`", ["https://opencode.ai/install"]),
            ("`fetch('https://api.example.com/v1?x=1#top')`", ["https://api.example.com/v1?x=1#top"]),
            ("`fetch(\"https://api.example.com/v2\")`", ["https://api.example.com/v2"]),
            ("`{'url':'https://example.com/a','m':'GET'}`", ["https://example.com/a"]),
            ("`{'a':'https://a.example','b':'https://b.example'}`", ["https://a.example", "https://b.example"]),
            ("`https://en.wikipedia.org/wiki/Murphy's_law`", ["https://en.wikipedia.org/wiki/Murphy's_law"]),
            ("`(https://en.wikipedia.org/wiki/Rust_(programming_language))`", ["https://en.wikipedia.org/wiki/Rust_(programming_language)"]),
            ("`http://[::1]`", ["http://[::1]"]),
            ("`http://[::1]:3000/api`", ["http://[::1]:3000/api"]),
            ("`http://[2001:db8::1]:8080/health`", ["http://[2001:db8::1]:8080/health"]),
            ("`https://example.com/a.`", ["https://example.com/a"]),
            ("`https://example.com/a,`", ["https://example.com/a"]),
            ("`https://example.com/a;`", ["https://example.com/a"]),
            ("`https://example.com/a:`", ["https://example.com/a"]),
            ("`https://example.com/a!`", ["https://example.com/a"]),
            ("`https://example.com/a?`", ["https://example.com/a"]),
            ("`{https://example.com}`", ["https://example.com"]),
            ("`<https://example.com/wrapped>`", ["https://example.com/wrapped"]),
            ("`<span>https://example.com/tag</span>`", ["https://example.com/tag"]),
            ("`https://github.com/anomalyco/rune/compare/dev...main`", ["https://github.com/anomalyco/rune/compare/dev...main"]),
            ("`curl https://a.example/x, https://b.example/y;`", ["https://a.example/x", "https://b.example/y"]),
            ("`curl http://[::ffff:192.0.2.1]:8080/path`", ["http://[::ffff:192.0.2.1]:8080/path"]),
            ("`これはhttps://例.invalid と https://example.org/東京。`", ["https://example.org/東京"]),
            ("`https://example.com/\u{200c}x`", ["https://example.com/\u{200c}x"]),
            ("`https://foo.test?\u{0301}value`", ["https://foo.test?\u{0301}value"]),
            ("`https://foo.test#\u{200d}title`", ["https://foo.test#\u{200d}title"]),
            ("`url=https://foo.dev/a\\n`", ["https://foo.dev/a"]),
        ]
        for (text, expected) in cases {
            let blocks = MarkdownParser.parseAST(text, dialect: enabled)
            #expect(links(blocks) == expected, "Autolink \(text)")
            #expect(links(MarkdownParser.parseAST(text)).isEmpty)
            if case let .para(inline)? = blocks.first {
                let bytes = Array(inline.text.utf8)
                let labels = inline.links.map { String(decoding: bytes[$0.start..<$0.end], as: UTF8.self) }
                #expect(labels == expected)
            }
        }
    }

    @Test func placeholdersUnsafeSchemesBareDomainsAndCodeBlocksStayPlain() {
        let cases = [
            "`www.example.com`",
            "`javascript:alert(1)`",
            "`data:text/html,<script>alert(1)</script>`",
            "`file:///etc/hosts`",
            "`mailto:user@example.com`",
            "`vbscript:msgbox(1)`",
            "`https://example.com/<id>`",
            "`http://host:<port>`",
            "`http://<host>:8080/api`",
            "`https://example.com/{id}`",
            "`https://example.com/${id}`",
            "`https://example.com/$id`",
            "`https://$HOST/api`",
            "``https://example.com/`cmd` ``",
            "`https://example.com/...`",
            "`https://example.com/...,`",
            "`https://example.com/...;`",
            "`(https://example.com/...),`",
            "`https://example.com/…`",
            "`https://example.com/…,`",
            "`(https://example.com/...)`",
            "`http://...`",
            "`https://*.example.com`",
            "`http://user:pass@example.com`",
            "`http://[placeholder]/api`",
            "`http://[::1]:<port>`",
            "`http://[::1]:`",
            "`http://[::1]:,`",
            "`(http://[::1]:)`",
            "`http://localhost:`",
            "`https://example.com:`",
            "`foohttps://example.com`",
            "`my_http://example.com`",
            "`https://`",
            "```\nhttps://in.fence.example\n```",
            "    https://in.indented.example\n",
            "`http://[::1%eth0]/`", "`http://[1:2:3]/`", "`http://[::1]x/`",
            "`http://[::1]:xyz/`", "`http://[::ffff:010.0.0.1]`",
        ]
        for text in cases {
            let found = links(MarkdownParser.parseAST(text, dialect: enabled))
            #expect(found.isEmpty, "Unexpected link \(found) in \(text)")
        }
    }

    @Test func mixedInlineBlocksAndIndependentProseOptOut() {
        let text = "Run `https://first.example` then visit https://second.example and [third](https://third.example)."
        let first = "https://first.example", second = "https://second.example", third = "https://third.example"
        #expect(links(MarkdownParser.parseAST(text, dialect: enabled)) == [first, second, third])
        #expect(links(MarkdownParser.parseAST(text, dialect: enabled.autolink(false))) == [first, third])
        #expect(links(MarkdownParser.parseAST(text)) == [second, third])
        let source = "# See `https://head.example`\n\n- Run `curl https://list.example/sh`\n\n"
            + "> Check `https://quote.example/q`\n\n| Link |\n| --- |\n| `https://table.example/t` |\n\n"
            + "`https://before.test` ![x](diagram.svg) `https://after.test`"
        let expected = ["https://head.example", "https://list.example/sh", "https://quote.example/q",
                        "https://table.example/t", "https://before.test", "https://after.test"]
        #expect(links(MarkdownParser.parseAST(source, dialect: enabled)) == expected)
        for dialect in [enabled, MarkdownDialect()] {
            #expect(links(MarkdownParser.parseAST("Visit http://[::1] and http://[::1]:3000/api.", dialect: dialect)).isEmpty)
        }
    }

    @Test func allStreamingPrefixesAndSettledCachesRespectDialect() {
        let source = "See `https://github.com/anomalyco/rune/pull/6513` and `curl -fsSL https://opencode.ai/install | bash` plus [`https://foo.com`](https://bar.com)."
        var prefix = ""
        for char in source {
            prefix.append(char)
            let blocks = MarkdownTailStream.parseStreaming(prefix, dialect: enabled).blocks
            _ = links(blocks)
            #expect(MarkdownDocCache.sharedStream.streamCached(prefix, dialect: enabled).blocks == blocks)
        }
        let blocks = MarkdownDocCache.shared.docCached(source, dialect: enabled).blocks
        #expect(MarkdownTailStream.parseStreaming(source, dialect: enabled).blocks == blocks)
        let off = MarkdownDocCache.shared.docCached(source, dialect: .init()).blocks
        #expect(links(off) == ["https://bar.com"])
        #expect(links(blocks) == ["https://github.com/anomalyco/rune/pull/6513", "https://opencode.ai/install", "https://bar.com"])
    }
}
