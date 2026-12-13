import Testing
import Rune
@testable import RuneKit

@Suite("Markdown bare URL boundaries, exclusions and streaming")
struct MarkdownAutolinkTests {
    private func links(_ source: String) -> [String] {
        guard case let .para(inline)? = MarkdownParser.parseDocument(source).blocks.first else { return [] }
        let styles = inline.spans.filter { $0.style == .link }.map { $0.start..<$0.end }
        let ranges = inline.links.map { $0.start..<$0.end }
        #expect(styles == ranges, "Incorrect style order for \(source)")
        return inline.links.map(\.url)
    }

    @Test func quotesPunctuationAndPairedDelimiters() {
        let site = "https://example.com"
        for (source, want) in [
            ("\"\(site)\"", site), ("'\(site)'", site),
            ("\"\(site)/a.\"", site + "/a"), ("'\(site)/a.'", site + "/a"),
            ("See:\(site)", site), ("url=\(site)", site),
            ("See:http://example.com:8080/a?x=1#top.", "http://example.com:8080/a?x=1#top"),
            ("—\(site)", site), ("\(site)—next", site), ("\(site)…more", site),
            ("“\(site)/curly”", site + "/curly"), ("‘\(site)/single’", site + "/single"),
            ("«\(site)/guil»", site + "/guil"), ("(\"\(site)/a_(b)\")", site + "/a_(b)"),
            ("('\(site)/a_(b)')", site + "/a_(b)"), ("{\(site)/users/{id}}", site + "/users/{id}"),
            ("{\(site)}", site), ("\(site)/Murphy's_law", site + "/Murphy's_law"),
            ("\(site)/file.md&amp;!", site + "/file.md&"), ("\(site)/[1]]", site + "/[1]"),
        ] {
            #expect(links(source) == [want], "\(source)")
        }
        #expect(MarkdownAutolink.scan(site + "/file.md&amp;!").map(\.url) == [site + "/file.md"])
        let hostile = site + "/path" + String(repeating: ")", count: 16_384)
        #expect(MarkdownAutolink.scan(hostile).map(\.url) == [site + "/path"])
    }

    @Test func unicodePunctuationTerminatesPathsWithoutTruncatingUnicodeWords() {
        let site = "https://example.com"
        for prefix in ["中文", "日本語", "한국어", "请看", "（", "【", "《", "「", "『", "〔", "“", "‘", "«", "｢"] {
            #expect(links(prefix + site) == [site])
        }
        for suffix in ["。", "，", "；", "：", "！", "？", "）", "】", "》", "」", "』", "〕", "”", "’", "»", "｣", "｡", "\u{200B}", "（", "、"] {
            #expect(links(site + suffix + "下一句") == [site])
        }
        for path in ["中文", "ジョン・レノン", "a_(b)", "한국어"] {
            #expect(links("请看(" + site + "/" + path + ")。下一句") == [site + "/" + path])
        }
        let mixed = "请看https://first.example，然后[中间](https://mid.example)，再看“https://last.example”。"
        #expect(links(mixed) == ["https://first.example", "https://mid.example", "https://last.example"])
    }

    @Test func bareDomainBoundariesAndIncompleteLinksStayPlain() {
        for source in ["See:www.example.com", "\"www.example.com\"", "'www.example.com'", "url=www.example.com",
                       "—www.example.com", "中文www.example.com。下一句"] {
            #expect(links(source) == ["http://www.example.com"])
        }
        for source in [
            "examplewww.com", "123www.example.com", "foo_www.example.com", "sub.www.example.com",
            "user@www.example.com", "path/www.example.com", "shttp://example.com", "foohttps://example.com",
            "123https://example.com", "[label](https://example.com", "[label](<https://example.com",
            "[label](www.example.com", "![alt](https://example.com", "`\"https://example.com\"`",
            "`See:https://example.com`", "```\nSee:https://example.com\n```",
            "<a href=\"https://example.com\">click</a>", "<a href='https://example.com'>click</a>",
            "<a href=https://example.com>click</a>", "<img src=\"https://example.com/a.png\" alt=\"pic\">",
            "<div data-url=\"https://example.com\">\nhello\n</div>",
        ] {
            #expect(links(source).isEmpty, "\(source)")
        }
        #expect(links("请看[文档](https://example.com/docs)。") == ["https://example.com/docs"])
        #expect(links("[see \"https://example.com\"](https://dest.example)") == ["https://dest.example"])
        #expect(links("<https://angle.example>") == ["https://angle.example"])
        // Standalone scanners still include Swift's email and angle-link extensions.
        let standalone = MarkdownAutolink.scan("user@www.example.com, <https://angle.example> WWW.example.com")
        #expect(standalone.map(\.url) == ["mailto:user@www.example.com", "https://angle.example", "http://WWW.example.com"])
    }

    @Test func headingsListsQuotesTablesAndEmphasis() throws {
        let source = "# 参考:https://heading.example。\n\n- \"https://list.example/item\"\n\n"
            + "> 请看https://quote.example/a，下一句\n\n| Col |\n|---|\n| ｢https://table.example/cell｣｡次 |\n\n"
            + "**bold \"https://strong.example/a\"**\n"
        let blocks = MarkdownParser.parseDocument(source).blocks
        try #require(blocks.count == 5)
        guard case let .heading(_, heading) = blocks[0],
              case let .list(_, items) = blocks[1], case let .para(item)? = items.first?.first,
              case let .quote(quote) = blocks[2], case let .para(quoted)? = quote.first,
              case let .table(table) = blocks[3], let cell = table.rows.first?.first,
              case let .para(emphasized) = blocks[4] else {
            Issue.record("Unexpected blocks"); return
        }
        let contents = [heading, item, quoted, cell, emphasized]
        let hosts = ["heading.example", "list.example/item", "quote.example/a", "table.example/cell", "strong.example/a"]
        for (inline, host) in zip(contents, hosts) {
            let dest = "https://" + host
            let link = try #require(inline.links.first)
            let label = String(decoding: inline.text.utf8.dropFirst(link.start).prefix(link.end - link.start), as: UTF8.self)
            #expect(inline.links.count == 1 && label == dest && link.url == dest)
        }
    }

    @Test func cacheMatchesFreshParseForEveryAppendAndMode() {
        let source = "Visit https://bare.example\nand [explicit](https://explicit.example) or <https://angle.example>.\n\n"
            + "- item www.list.example\n  line two\n\n> quote https://quote.example\n> continued\n\n"
            + "| Col |\n|---|\n| https://table.example |\n\ntail *open https://tail.example"
        let modes = [true, false].flatMap { auto in
            [false, true].map { MarkdownDialect(autolink: auto, hardBreaks: $0) }
        }
        let cache = MarkdownDocCache()
        for count in 1...source.utf8.count {
            let doc = String(source.prefix(count))
            for mode in modes {
                let fresh = MarkdownParser.parseDocument(doc, dialect: mode)
                let freshTail = MarkdownTailStream.parseStreaming(doc, dialect: mode)
                let stored = cache.docCached(doc, dialect: mode)
                let tail = cache.streamCached(doc, dialect: mode)
                guard fresh == stored, freshTail == tail else {
                    Issue.record("Cache diverged at byte \(count) for \(mode), settled \(fresh == stored), streaming \(freshTail == tail)")
                    return
                }
            }
        }
    }

    @Test func disabledAutolinkingStillExtendsOnlyTheTailAndResolvesLateReferences() {
        func measure(auto: Bool, paragraph: String) -> (blocks: Int, bytes: Int) {
            let cache = MarkdownDocCache()
            var doc = String(repeating: paragraph, count: 4096) + "Tail"
            _ = cache.streamCached(doc, autolink: auto)
            let p = cache.fullParseCount, b = cache.reparsedBytes, r = cache.reparsedBlockCount
            for _ in 0..<5 {
                doc.append("x")
                _ = cache.streamCached(doc, autolink: auto)
            }
            #expect(cache.fullParseCount == p && cache.incrementalExtendCount == 5)
            return (cache.reparsedBlockCount - r, cache.reparsedBytes - b)
        }
        let on = measure(auto: true, paragraph: "Stable plain paragraph.\n\n")
        let off = measure(auto: false, paragraph: "Stable other paragraph.\n\n")
        #expect(on.blocks == off.blocks && on.bytes == off.bytes)
        #expect(off.bytes <= 256)
        let prefix = "See [guide] and https://plain-ref.example.\n\nMiddle paragraph.\n\nTail paragraph."
        let source = prefix + "\n\n[guide]: https://resolved.example"
        let mode = MarkdownDialect().autolink(false)
        for streaming in [true, false] {
            let cache = MarkdownDocCache()
            func parse(_ input: String) -> MarkdownParsedDoc {
                streaming ? cache.streamCached(input, dialect: mode) : cache.docCached(input, dialect: mode)
            }
            _ = parse(prefix)
            let result = parse(source)
            #expect(cache.fullParseCount == 2 && cache.incrementalExtendCount == 0)
            let fresh = streaming ? MarkdownTailStream.parseStreaming(source, dialect: mode)
                : MarkdownParser.parseDocument(source, dialect: mode)
            #expect(result == fresh)
            guard case let .para(first)? = result.blocks.first else { Issue.record("Missing first block"); return }
            #expect(first.links.map(\.url) == ["https://resolved.example"])
        }
    }
}

extension MarkdownAutolinkTests {
    @Test func appendingWithAutolinkOffKeepsExplicitLinksAndSettledBlocks() {
        let base = "First https://bare-settled.example and [link](https://explicit.example).\n\n"
            + "Second paragraph with www.plain-settled.example.\n\n"
            + "Tail with https://bare-tail.example and [tail link](https://tail.example)\n"
        let rt = Runtime(state: base, viewport: Vec2(480, 400)) { source, _ in
            let md = Markdown(source).streaming().autolink(false)
                .onLink { (_: inout String, _: String) in }
                .render(.neutral(dark: true)).key("md")
            return col().w(480).child(md)
        }
        _ = rt.frame(at: 0)
        Markdown.resetBlockBuilds()
        rt.update(at: 0) { doc, tx in tx.instant(); doc += "more tail words" }
        _ = rt.frame(at: 1.0 / 60)
        #expect(Markdown.blockBuilds == 0)
        for url in ["https://explicit.example", "https://tail.example"] {
            let point = rt.find(url)
            #expect(point != nil, "\(url)")
        }
        for url in ["https://bare-settled.example", "http://www.plain-settled.example", "https://bare-tail.example"] {
            let point = rt.find(url)
            #expect(point == nil, "\(url)")
        }
    }
}
