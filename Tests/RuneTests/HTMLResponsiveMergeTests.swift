import Foundation
import Testing
@testable import Rune

struct HTMLResponsiveMergeTests {
    private func node(
        _ path: String, depth: Int = 1, tag: String = "div", attrs: String = "", inner: String = "",
        width: Float = 0, declarations: [ExportNode.Declaration] = []
    ) -> ExportNode {
        ExportNode(path: path, depth: depth, tag: tag, attrs: attrs, inner: inner, decls: declarations,
                   width: width, text: !inner.isEmpty)
    }

    @Test func tenBreakpointsAndSharedRulesBeyondSix() {
        let widths: [(Float, [ExportNode])] = (0..<10).map { i in
            let props: [ExportNode.Declaration] = [.init("gap", "\(i)px")]
            let a = node("a", depth: 0, declarations: props)
            let b = node("b", depth: 0, declarations: props)
            return (Float(320 + i * 100), [a, b])
        }
        let page = HTMLPageExporter.pageWithCount(widths)
        #expect(page.elementCount == 2)
        #expect(page.body.components(separatedBy: "class=\"a0 b0 c0 d0 e0 f0 r6_0 r7_0 r8_0 r9_0\"").count == 3)
        #expect(page.css.components(separatedBy: "@media").count == 10)
        #expect(page.css.contains("@media (min-width:1220px){.r9_0{gap:9px}}"))
        var unchanged = widths
        unchanged.append((1400, widths[9].1))
        let same = HTMLPageExporter.page(unchanged)
        #expect(same.css == page.css && same.body == page.body)
    }

    @Test func preservesSiblingOrderSubtreesAndUniqueIDs() throws {
        let root = node("root", depth: 0, tag: "main")
        let a = node("a", attrs: " id=\"a\" aria-label=\"title\"", inner: "alpha")
        let b = node("b", attrs: " id=\"b\" data-testid=\"keep-id\"", inner: "beta")
        let old = node("title", tag: "h1", attrs: " id=\"heading\"", inner: "narrow")
        let new = node("title", tag: "h1", attrs: " id=\"heading\"", inner: "wide")
        let panel = node("panel", attrs: " role=\"region\"")
        let child = node("label", depth: 2, inner: "panel-child")
        let small = [root, a, b, old]
        let big = [root, b, a, panel, child, new]
        let page = HTMLPageExporter.pageWithCount([(360, small), (1080, big)])
        #expect(page.elementCount == 8)
        for id in ["a", "b", "heading"] {
            #expect(page.body.components(separatedBy: " id=\"\(id)\"").count == 2)
        }
        #expect(page.body.components(separatedBy: "data-testid=\"keep-id\"").count == 3)
        #expect(page.body.contains("panel-child</div></div>"))
        #expect(page.body.contains("role=\"region\""))
        #expect(page.body.contains("narrow") && page.body.contains("wide"))
        let firstB = try #require(page.body.range(of: "beta"))
        let alpha = try #require(page.body.range(of: "alpha"))
        let lastB = try #require(page.body.range(of: "beta", options: .backwards))
        #expect(firstB.lowerBound < alpha.lowerBound && alpha.lowerBound < lastB.lowerBound)
        #expect(page.css.contains("display:none"))
        #expect(page.css.contains("display:flex"))
    }

    @Test func emptyNarrowSnapshotStillEmitsMiddleOnlyNode() {
        let middle = node("middle", depth: 0, inner: "middle-only")
        let page = HTMLPageExporter.page([(320, []), (680, [middle]), (900, [])])
        #expect(page.body == "<div data-rune-static class=\"t a0 b0 c0\">middle-only</div>")
        #expect(page.css.hasSuffix(".a0{display:none}@media (min-width:680px){.b0{display:flex}}@media (min-width:900px){.c0{display:none}}"))
    }

    @Test func imageIdentityIgnoresGeometryAndRestoresBlockDisplay() {
        func image(_ width: Float, lazy: Bool) -> ExportNode {
            let attrs = " src=\"pic.png\" alt=\"Photo\" width=\"\(Int(width))\" height=\"30\" srcset=\"pic.png 2x\""
            return node("pic", depth: 0, tag: "img", attrs: attrs + (lazy ? " loading=\"lazy\"" : ""), width: width)
        }
        var widths: [(Float, [ExportNode])] = [(320, [image(160, lazy: true)])]
        for i in 1...5 { widths.append((Float(320 + i * 80), [])) }
        widths.append((800, [image(600, lazy: false)]))
        let page = HTMLPageExporter.pageWithCount(widths)
        #expect(page.elementCount == 1)
        #expect(!page.body.contains("loading="))
        #expect(page.body.contains("sizes=\"(min-width:800px) 75vw,50vw\""))
        #expect(page.css.contains("@media (min-width:800px){.r6_0{display:block}}"))
        #expect(page.css.contains("[data-rune-static] :where(img){display:block}"))
    }
}
