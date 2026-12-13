import Foundation
import Testing
@testable import RuneKit

@Suite("Markdown Unicode math and streaming boundaries")
struct MarkdownUnicodeMathTests {
    private let suffix = MarkdownDialect().mathAllowSuffix()

    private func equations(_ doc: MarkdownParsedDoc) -> [String] {
        var results: [String] = []
        var stack = Array(doc.blocks.reversed())
        func collect(_ inline: MarkdownInline) {
            for span in inline.spans where span.style == .math {
                results.append(String(decoding: inline.text.utf8.dropFirst(span.start).prefix(span.end - span.start), as: UTF8.self))
            }
        }
        while let block = stack.popLast() {
            switch block {
            case let .heading(_, inline), let .para(inline): collect(inline)
            case let .list(_, items): for item in items.reversed() { stack += item.reversed() }
            case let .quote(blocks): stack += blocks.reversed()
            case let .table(t):
                t.head.forEach(collect)
                for row in t.rows { row.forEach(collect) }
            default: break
            }
        }
        return results
    }

    private func equations(_ source: String, _ mode: MarkdownDialect = .init()) -> [String] {
        equations(MarkdownParser.parseDocument(source, dialect: mode))
    }

    @Test func trailingDollarsAreProseAndUnicodeStreamsStayConsistent() throws {
        for source in ["你好$$", "公式：$$", "—$$", "€$$", "🎉$$", "a🎉$$", "hello$$", "abc$$", "  你好$$  "] {
            let doc = MarkdownParser.parseDocument(source)
            guard case let .para(inline)? = doc.blocks.first else { Issue.record("No prose \(source)"); continue }
            #expect(inline.text == source.trimmingCharacters(in: .whitespaces))
            #expect(equations(doc).isEmpty)
        }
        let cache = MarkdownDocCache()
        for text in ["公式：$$x^2 + y^2$$", "你好$$\nφ_2(x)\n=\n∫ ∂P/∂y\n$$\n", "$$φ + ∫$$\n", "> 中文：$$a + b$$\n"] {
            for end in 1...text.count {
                let prefix = String(text.prefix(end))
                let cached = cache.streamCached(prefix)
                let fresh = MarkdownTailStream.parseStreaming(prefix, dialect: .init())
                #expect(cached == fresh)
            }
        }
        for input in ["$$φ + ∫$$", "  $$φ + ∫$$  ", "> $$φ + ∫$$\n"] {
            let doc = MarkdownParser.parseDocument(input)
            let source = try #require(doc.sources.first)
            #expect(source.language == "math")
        }
    }

    @Test func cjkSuffixAndPunctuationLeaveTextAndMapOffsetsUnchanged() throws {
        for (source, expected) in [
            ("若$x$成立", ["$x$"]), ("令 $x^2$，再求导", ["$x^2$"]), ("结果为 $x^2$。", ["$x^2$"]),
            ("因此$x^2$是正数", ["$x^2$"]), ("若 $x$ 成立", ["$x$"]),
            ("若$x$和$y$满足$x^2+y^2=1$，则成立。", ["$x$", "$y$", "$x^2+y^2=1$"]),
            ("（$x$）与「$y$」—$z$—说明", ["$x$", "$y$", "$z$"]), ("値は$a+b$です", ["$a+b$"]),
        ] {
            let doc = MarkdownParser.parseDocument(source)
            guard case let .para(inline)? = doc.blocks.first, case let .inline(map)? = doc.maps.first else {
                Issue.record("Expected mapped paragraph for \(source)"); continue
            }
            #expect(equations(doc) == expected)
            #expect(inline.text == source)
            for needle in expected {
                let match = try #require(source.range(of: needle))
                let start = source.utf8.distance(from: source.startIndex, to: match.lowerBound)
                let range = start..<(start + needle.utf8.count)
                #expect(map.mapRanges([range], in: inline.text) == [range])
            }
        }
        for input in ["# 若$x$成立", "- 若$x$成立\n", "> 若$x$成立\n", "**若$x$成立**", "[若$x$成立](https://example.com)"] {
            #expect(equations(input) == ["$x$"])
        }
        #expect(equations("| 若$x$成立 |\n|---|\n| $x^2$。 |\n") == ["$x$", "$x^2$"])
        for input in ["$x$y", "$x$1", "$x$_", "$x$A", "若$x$y", "a$x$成立", "1$x$。", "价格从$5到$10元", "花费 $5 和 $6。",
                      "若\\$x$成立", "若$x\\$成立", "若$ x$成立", "若$x $成立", "若`$x$`成立", "若$x成立"] {
            #expect(equations(input).isEmpty, "\(input)")
        }
    }

    @Test func suffixModeIsOptInAndCannotConsumePricesOrNumericSuffixes() {
        for input in ["Implement a $(2+1)$D UPPE solver.", "$(2+1)$D", "$n$th order", "$x$s", "$x$y", "$x$_", "$HOME/$USER", "$PATH:$HOME"] {
            #expect(equations(input).isEmpty, "\(input)")
        }
        for (source, expected) in [
            ("Implement a $(2+1)$D UPPE solver.", ["$(2+1)$"]),
            ("The $n$th term and $x$s in $(3+1)$D.", ["$n$", "$x$", "$(3+1)$"]),
            ("$k$th-order and $x$_0", ["$k$", "$x$"]),
            ("# $(2+1)$D solver", ["$(2+1)$"]), ("- $n$th item\n", ["$n$"]),
            ("> $(2+1)$D\n", ["$(2+1)$"]), ("| a | b |\n|---|---|\n| $(2+1)$D | $n$th |\n", ["$(2+1)$", "$n$"]),
            ("| $(2+1)$D | $n$th |", ["$(2+1)$", "$n$"]), ("**$(2+1)$D** and *$n$th*", ["$(2+1)$", "$n$"]),
            ("[$(2+1)$D](https://example.com)", ["$(2+1)$"]), ("costs $5 and $10 for $(2+1)$D", ["$(2+1)$"]),
        ] {
            #expect(equations(source, suffix) == expected, "\(source)")
        }
        for input in ["$0.60", "$5", "$10", "$5 and $6", "costs $5 and $10.", "$10 to $20", "$5.00/$6.00",
                      "$5$10", "$x$0", "$x$1", "a$x$ b", "a$(2+1)$D", "1$(2+1)$D", "$ (2+1)$D", "$(2+1) $D",
                      "`$(2+1)$D`", "$(2+1)D", "$$", "$$$x$$$"] {
            #expect(equations(input, suffix).isEmpty, "\(input)")
        }
    }

    @Test func appendingSuffixesKeepsCompletedMathInStreamingCache() throws {
        let cache = MarkdownDocCache()
        for (text, needle) in [
            ("Implement a $(2+1)$D UPPE solver.", "$(2+1)$"),
            ("Before\n\nImplement a $(2+1)$D UPPE solver.", "$(2+1)$"),
            ("The $n$th order term.", "$n$"), ("**$(2+1)$D solver**", "$(2+1)$"),
        ] {
            let match = try #require(text.range(of: needle))
            let end = text.distance(from: text.startIndex, to: match.upperBound)
            for n in 1...text.count {
                let prefix = String(text.prefix(n))
                let expected = n >= end ? [needle] : []
                let fresh = MarkdownTailStream.parseStreaming(prefix, dialect: suffix)
                let cached = cache.streamCached(prefix, dialect: suffix)
                #expect(equations(fresh) == expected, "\(prefix)")
                #expect(cached == fresh)
            }
        }
        #expect(equations(cache.streamCached("Implement a $(2+1)$")) == ["$(2+1)$"])
        #expect(equations(cache.streamCached("Implement a $(2+1)$D")).isEmpty)
    }
}
