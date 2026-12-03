import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@Suite("Markdown Phase 2 Parity Tests (#882, #853)", .serialized)
struct MarkdownPhase2ParityTests {

    private static func collectTextElements<S>(_ root: El<S>) -> [El<S>] {
        var out: [El<S>] = []
        func walk(_ el: El<S>) {
            if el.role == .text || el.plainText != nil || (el.richSpans != nil && !el.richSpans!.isEmpty) {
                out.append(el)
            }
            for child in el.children {
                walk(child)
            }
        }
        walk(root)
        return out
    }

    // #941 (`d77610b5`) removed #882's `Flow.growing`: the last block of a source still streaming
    // in no longer opts out of pretty wrap, so a streaming reply wraps prettily too, as Desktop's.
    @Test("#882/#941: Streaming Markdown keeps pretty wrap on every block, the growing last block too")
    @MainActor
    func streamingLastBlockWrapGreedy() {
        defer { TextSystem.setPrettyWrap(false) }
        TextSystem.setPrettyWrap(true)

        let source = "First settled paragraph with enough prose.\n\nSecond active trailing paragraph still streaming"
        let style = MarkdownStyle.fromKit(Kit.neutral(dark: true))
        let streamingRoot: El<Int> = Markdown(source).streaming(true).render(style)
        let settledRoot: El<Int> = Markdown(source).streaming(false).render(style)

        let streamingTexts = Self.collectTextElements(streamingRoot).filter {
            let txt = $0.plainText ?? $0.richSpans?.map(\.text).joined() ?? ""
            return txt.contains("First settled") || txt.contains("Second active")
        }
        let settledTexts = Self.collectTextElements(settledRoot).filter {
            let txt = $0.plainText ?? $0.richSpans?.map(\.text).joined() ?? ""
            return txt.contains("First settled") || txt.contains("Second active")
        }

        #expect(streamingTexts.count == 2)
        #expect(settledTexts.count == 2)
        // Upstream 0fe180b4b: paragraphs always wrap greedily (browser prose layout), so a
        // streamed reply never re-breaks lines or changes height on the frame streaming ends.
        if streamingTexts.count == 2 {
            #expect(streamingTexts[0].isWrapGreedy == true)
            #expect(streamingTexts[1].isWrapGreedy == true)
        }
        for el in settledTexts {
            #expect(el.isWrapGreedy == true)
        }
    }

    @Test("#853: Inline code keeps its own inlineCodeWeight inside bold and linked bold Markdown spans")
    @MainActor
    func inlineCodeWeightOverridesBold() throws {
        let style = MarkdownStyle.fromKit(Kit.neutral(dark: true))
            .inlineCodeFont(scale: 0.9, weight: 530)
            .inlineCodePad(4)

        let root: El<Int> = Markdown("**bold `code` bold**").render(style)
        let richEl = try #require(Self.collectTextElements(root).first { el in
            el.richSpans?.contains(where: { $0.text.contains("code") }) == true
        })
        let spans = try #require(richEl.richSpans)

        let boldSpans = spans.filter { $0.text.contains("bold") }
        let codeSpans = spans.filter { $0.text.trimmingCharacters(in: .whitespaces) == "code" || ($0.monospace && $0.text.contains("code")) }
        #expect(boldSpans.count == 2)
        #expect(!codeSpans.isEmpty)
        for sp in boldSpans {
            #expect(sp.weight == style.strongWeight)
        }
        for sp in codeSpans {
            #expect(sp.weight == 530)
            #expect(sp.monospace)
        }

        // Code inside a link inside bold text also retains inlineCodeWeight (530) over strongWeight.
        let linkedRoot: El<Int> = Markdown("**[`linked_code`](https://example.com) tail**").render(style)
        let linkedEl = try #require(Self.collectTextElements(linkedRoot).first { el in
            el.richSpans?.contains(where: { $0.text.contains("linked_code") }) == true
        })
        let linkedCode = try #require(linkedEl.richSpans?.first(where: { $0.text.contains("linked_code") }))
        let linkedTail = try #require(linkedEl.richSpans?.first(where: { $0.text.contains("tail") }))
        #expect(linkedCode.weight == 530)
        #expect(linkedTail.weight == style.strongWeight)
    }
}
