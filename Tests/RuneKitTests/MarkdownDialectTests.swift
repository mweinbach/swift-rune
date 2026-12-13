import Testing
import Rune
@testable import RuneKit

@Suite("Markdown dialects, literal HTML and inline math suffixes")
struct MarkdownDialectTests {
    private let html = MarkdownDialect().htmlAsText()
    private let suffix = MarkdownDialect().mathAllowSuffix()

    private func inline(_ markdown: Markdown) throws -> MarkdownInline {
        guard case let .para(content)? = markdown.blocks().first else {
            throw NoParagraph()
        }
        return content
    }

    struct NoParagraph: Error {}

    private func math(_ md: Markdown) throws -> [String] {
        let i = try inline(md)
        return i.spans.filter { $0.style == .math }.map { span in
            String(decoding: i.text.utf8.dropFirst(span.start).prefix(span.end - span.start), as: UTF8.self)
        }
    }

    @Test func defaultsAndBuilderCopiesKeepEveryOptionSeparate() throws {
        let src = "first <hello>\n$n$th https://example.org"
        let base = Markdown(src)
        let alternate = base.autolink(false).hardBreaks().htmlAsText().mathAllowSuffix()
        let all = Markdown.Dialect(autolink: false, hardBreaks: true, htmlAsText: true, mathAllowSuffix: true)
        #expect(base.dialect == .init())
        #expect(alternate.dialect == all)
        #expect(try inline(alternate).text == src)
        #expect(try inline(base).links.count == 1)
        #expect(try inline(alternate).links.isEmpty)
        #expect(try math(base).isEmpty)
        #expect(try math(alternate) == ["$n$"])
        let view = MarkdownView<Int>(src).dialect(all).htmlAsText(false).mathAllowSuffix(false)
        #expect(view.config.dialect == .init(autolink: false, hardBreaks: true))
    }

    @Test func inlineAndSurroundingStylesSurviveWhileTagsStayLiteral() throws {
        for (source, expected, style) in [
            ("**use <b>here</b>**", "use <b>here</b>", MarkdownInlineStyle.strong),
            ("~~<tag>~~", "<tag>", .strike),
            ("[click <here>](https://example.org)", "click <here>", .link),
        ] {
            let content = try inline(Markdown(source).htmlAsText())
            #expect(content.text == expected)
            #expect(content.spans == [MarkdownStyleSpan(start: 0, end: expected.utf8.count, style: style)])
        }
        #expect(try inline(Markdown("use <b>here</b>")).text == "use here")
        for source in ["Visit <https://example.org> or <name@example.org>.", "\u{60}<name>\u{60}", "~~~html\n<div>\nx\n</div>\n~~~"] {
            #expect(Markdown(source).blocks() == Markdown(source).htmlAsText().blocks())
        }
        #expect(Markdown("![<alt>](pic.png)").htmlAsText().blocks() == [.image(src: "pic.png", alt: "<alt>", title: "")])
    }

    @Test func rawBlocksKeepIndentedLinesAndSkipInlineParsing() throws {
        for raw in ["<div>\n  <span>**literal**</span>\n$x+1$\n</div>", "<pre>\na\n\nb\n</pre>",
                    "<!--\na\n\nb\n-->", "<name>"] {
            for line in ["\n", "\r\n"] {
                let src = raw.split(separator: "\n", omittingEmptySubsequences: false).joined(separator: line) + line + line + "after"
                let p = Markdown(src).htmlAsText()
                #expect(p.blocks() == [.para(.init(text: raw)), .para(.init(text: "after"))])
                #expect(Markdown(src).blocks() == [.para(.init(text: "after"))])
            }
        }
        let quote = Markdown("> <div>\n> hello\n> </div>").htmlAsText()
        #expect(quote.blocks() == [.quote([.para(.init(text: "<div>\nhello\n</div>"))])])
        let list = Markdown("- intro\n  <div>\n  hello\n  </div>").htmlAsText()
        #expect(list.blocks() == [.list(start: nil, items: [[.para(.init(text: "intro")), .para(.init(text: "<div>\nhello\n</div>"))]])])
    }

    @Test func multilineTagsMapPastCRLFAndContainerMarkers() throws {
        let source = "你好 <span\r\nclass=\"a\">x</span>"
        for hard in [true, false] {
            let md = Markdown(source).dialect(html).hardBreaks(hard)
            let expected = "你好 <span" + (hard ? "\n" : " ") + "class=\"a\">x</span>"
            let content = try inline(md)
            #expect(content.text == expected)
            let offset = "你好 <span\r\n".utf8.count
            let oldClass = offset..<(offset + 9)
            #expect(md.find("class=\"a\"") == [oldClass])
            guard case let .inline(map)? = md.document().maps.first else { throw NoParagraph() }
            let label = map.mapRanges([oldClass], in: content.text)
            #expect(label == [(offset - 1)..<(offset + 8)])
            let tag = map.mapRanges([7..<(offset + 10)], in: content.text)
            #expect(tag == [7..<(offset + 9)])
        }
    }

    @Test func pendingAndCompleteTablesPassTheDialectToTheirCells() throws {
        for tail in ["", "\n|---|---|\n| a | <parcel_id> |"] {
            let md = Markdown("| <col> | <val> |" + tail).htmlAsText()
            guard case let .table(table)? = md.blocks().first else { throw NoParagraph() }
            #expect(table.head.map(\.text) == ["<col>", "<val>"])
            if !tail.isEmpty { #expect(table.rows[0][1].text == "<parcel_id>") }
        }
    }

    @Test func pandocSuffixRejectsDigitsAndKeepsTheOriginalByteOffsets() throws {
        for text in ["Implement a $(2+1)$D UPPE solver.", "$n$th order", "$x$s", "$x$y", "$x$_"] {
            #expect(try math(Markdown(text)).isEmpty)
            #expect(try math(Markdown(text).mathAllowSuffix()).count == 1)
        }
        for text in ["$3$4", "$x$2", "word$x$th", "$ x$th", "$x $th"] {
            #expect(try math(Markdown(text).dialect(suffix)).isEmpty)
        }
        let source = "The $n$th term and $x$s in $(3+1)$D."
        let expr = Markdown(source).mathAllowSuffix()
        #expect(try math(expr) == ["$n$", "$x$", "$(3+1)$"])
        #expect(try inline(expr).text == source)
        #expect(expr.find("$n$") == [4..<7])
        for tail in ["", "t", "th", "th term"] {
            let streamed = Markdown("The $n$" + tail).mathAllowSuffix().streaming()
            #expect(try math(streamed) == ["$n$"])
        }
    }

    @Test func cacheSearchAndRenderedDocumentShareOptionsAndKeepModesSeparate() {
        let source = "title <v2>\n$n$th"
        let cache = MarkdownDocCache()
        let dialects = [MarkdownDialect(), html, suffix, html.mathAllowSuffix().hardBreaks()]
        for dialect in dialects {
            #expect(cache.docCached(source, dialect: dialect) == MarkdownParser.parseDocument(source, dialect: dialect))
            #expect(cache.peek(source, dialect: dialect, streaming: true) == nil)
            #expect(cache.streamCached(source, dialect: dialect) == cache.docCached(source, dialect: dialect))
        }
        #expect(cache.fullParseCount == dialects.count * 2)
        let rendered = MarkdownRendered(source, dialect: html)
        #expect(rendered.texts() == ["title <v2> $n$th"])
        #expect(rendered.find(source, "<v2>") == [[6..<10]])
        #expect(Markdown.find(source, "<v2>", dialect: html) == [[6..<10]])
        #expect(MarkdownFind.find(source, "<v2>").isEmpty)
        #expect(MarkdownRendered(source).find(source, "<v2>").isEmpty)
    }
}
