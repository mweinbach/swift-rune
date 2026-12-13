import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@Suite("Markdown inline hooks and streaming motion")
struct MarkdownInlineTextTests {
    private func descendants(_ node: El<Void>) -> [El<Void>] {
        [node] + node.children.flatMap(descendants)
    }

    @Test func contextsCoverNestedBlocksAndTableCells() {
        let source = """
        ## Title

        > - item

        | name | count |
        | --- | --- |
        | first | 1 |
        """
        let doc: MarkdownView<Void> = Markdown(source).onInlineText { context, content in
            let kind: String
            switch context.kind {
            case .paragraph: kind = context.inList && context.inQuote ? "quoted-item" : "paragraph"
            case .heading(let level): kind = "h\(level)"
            case .tableHeader: kind = "header"
            case .tableCell: kind = "cell"
            }
            return InlineDecorations(highlights: [TextHighlight(0..<content.utf8.count, bg: .black, key: kind)])
        }
        let all = descendants(doc.build(Kit.neutral(dark: false)))
        let keys = Set(all.flatMap { $0.textHighlights ?? [] }.compactMap(\.key))
        #expect(keys.contains("quoted-item"))
        #expect(keys.contains("h2"))
        #expect(keys.contains("header"))
        #expect(keys.contains("cell"))
        #expect(!doc.canMemoInline)
        #expect(doc.onInlineTextKey("stable").canMemoInline)
    }

    @Test func unicodeBoundariesAndOverlappingBoxes() throws {
        let kit = Kit.neutral(dark: true)
        let ctx = InlineTextCtx(kind: .paragraph, font: kit.ty.ui, color: kit.c.textBase,
            style: MarkdownStyle.fromKit(kit), text: "éabc xyz", spans: [
                MarkdownStyleSpan(start: 2, end: 5, style: .strong),
                MarkdownStyleSpan(start: 6, end: 9, style: .code)
            ], links: [], listDepth: 0, inQuote: false, streaming: false, selectable: true)
        #expect(ctx.plainRuns() == [0..<6])
        #expect(ctx.isPlain(2..<5))
        #expect(!ctx.isPlain(1..<2))
        #expect(ctx.isPlain(6..<6))
        #expect(!ctx.isPlain(7..<7))
        let box = InlineBox(width: 55, height: 20)
        let raw = InlineDecorations<Void>()
            .withSpan(RichSpan(1..<2).bold())
            .withSpan(RichSpan(0..<2).bold())
            .withHighlight(TextHighlight(0..<10, bg: .white))
            .withBoxReplacing(3..<6, slot: box, child: el())
            .withBoxReplacing(2..<5, slot: box, child: el())
            .withBoxAt(1, slot: box, child: el())
            .withBoxAt(4, slot: box, child: el())
            .withBoxAt(9, slot: box, child: el())
        let decor = try #require(raw.validated(in: ctx))
        #expect(decor.spans == [RichSpan(0..<2).bold()])
        #expect(decor.highlights.isEmpty)
        #expect(decor.boxes.map(\.placement) == [.replace(2..<5), .at(9)])
        let widths = decor.widths((20, 80), spans: [TextSpan(ctx.text)], font: ctx.font)
        #expect(widths.0 >= 55)
        #expect(widths.1 > 110)
    }

    @Test func callerSpansPreserveMarkdownAndFind() throws {
        let document: MarkdownView<Void> = Markdown("**Hello** @dev").selectable().highlight(2..<7)
            .onInlineText { _, _ in
                InlineDecorations<Void>()
                    .withSpan(RichSpan(0..<5).color(.white))
                    .withHighlight(TextHighlight(6..<10, bg: .black, key: "mention"))
                    .withInlineBox(.replace(6..<10, slot: InlineBox(width: 60, height: 24), child: text("Developer"))
                        .copyReplaced(false).a11yExcludeReplaced(true))
            }
        let all = descendants(document.build(Kit.neutral(dark: true)))
        let leaf = try #require(all.first { $0.richSpans?.first?.text == "Hello" })
        #expect(leaf.richSpans?.first?.color == .white)
        #expect(leaf.richSpans?.first?.weight != nil)
        #expect(leaf.textHighlights?.count == 2)
        #expect(leaf._cold?.inlineBoxes?.first?.offset == 6)
        #expect(leaf.uncopiedRanges == [6..<10])
        #expect(leaf.a11yLabel == "Hello ")
    }

    @Test func streamingMotionIsIndependentOfParsingAndExplicitReveal() throws {
        let kit = Kit.neutral(dark: false)
        let base = Markdown("Hello **world").streaming()
        let still = base.streamingMotion(false)
        #expect(still.isStreaming)
        #expect(base.hasStreamingMotion)
        #expect(!still.hasStreamingMotion)
        let stillText = try #require(descendants(still.build(kit)).first { $0.richSpans != nil })
        let explicitText = try #require(descendants(still.reveal(0.4).build(kit)).first { $0.richSpans != nil })
        #expect(stillText.textReveal < 0)
        #expect(explicitText.textReveal == 0.4)
    }

    @Test func keyedCallbacksOnlyRebuildLinkedBlocks() {
        let links = Markdown.UncachedRenderCounter()
        let plain = Markdown.UncachedRenderCounter()
        let rt = Runtime(state: 0, viewport: Vec2(480, 300)) { generation, _ in
            Markdown("[Rune](https://rune.example)\n\nOther paragraph\n\nOpen").streaming()
                .onLinkKey(generation)
                .onLink { (_: inout Int, _, _) in }
                .onInlineText { context, text in
                    if !context.links.isEmpty { links.increment() }
                    if text == "Other paragraph" { plain.increment() }
                    return InlineDecorations<Int>()
                }
                .onInlineTextKey(0)
                .build(Kit.neutral(dark: true))
        }
        rt.frame(at: 0)
        #expect(links.take() >= 1)
        #expect(plain.take() >= 1)
        rt.update(at: 0.1) { generation, _ in generation += 1 }
        rt.frame(at: 0.2)
        #expect(links.take() >= 1)
        #expect(plain.take() == 0)
        rt.markNeedsCommit()
        rt.frame(at: 0.3)
        #expect(links.take() == 0)
    }

    @Test func buttonSlotTintFollowsFinalVariant() throws {
        let kit = Kit.neutral(dark: false)
        let button = Button<Void>("Save")
            .leadingWith { el().key("before").bg($0) }
            .trailingWith { el().key("after").bg($0) }
            .variant(.ghostMuted).pressed(true).build(kit)
        #expect(button.children.compactMap(\.keyId) == ["before", "label", "after"])
        #expect(button.children.first?.background == kit.c.iconBase)
        #expect(button.children.last?.background == kit.c.iconBase)
        #expect(button.children.allSatisfy { $0.isA11yHidden })
    }
}
