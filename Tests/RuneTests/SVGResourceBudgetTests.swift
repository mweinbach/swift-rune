import Foundation
import Testing
@testable import Rune

@Suite("Raster SVG resource and style budgets")
struct SVGResourceBudgetTests {
    private func xml(_ body: String) -> String {
        "<svg xmlns='http://www.w3.org/2000/svg' width='8' height='8'>\(body)</svg>"
    }

    private func sub(_ body: String) -> String {
        let data = Data(xml(body).utf8).base64EncodedString()
        return "<image width='8' height='8' href='data:image/svg+xml;base64,\(data)'/>"
    }

    private func checked(_ body: String) throws -> String {
        var count = 0
        return try ImageSVGSecurity.prepareSVGText(Data(xml(body).utf8), subCount: &count)
    }

    private func reject(
        _ body: String, _ hint: String? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        do {
            _ = try checked(body)
            Issue.record("Oversized SVG accepted \(body.prefix(100))", sourceLocation: sourceLocation)
        } catch let failure as ImageLoadError {
            if let hint { #expect(failure.message.contains(hint), "\(failure)", sourceLocation: sourceLocation) }
        } catch {
            Issue.record("Expected an image load error, got \(error)", sourceLocation: sourceLocation)
        }
    }

    private func graph(
        _ tag: String, property: String, levels: Int = 17, branch: (Int) -> String
    ) -> String {
        var body = "<defs><\(tag) id='a0'><rect width='8' height='8'/></\(tag)>"
        for i in 1...levels { body += "<\(tag) id='a\(i)'>\(branch(i - 1))</\(tag)>" }
        return body + "</defs><rect width='8' height='8' \(property)='url(#a\(levels))'/>"
    }

    @Test func recursiveResourcesAndCycles() throws {
        for (tag, property) in [("mask", "mask"), ("clipPath", "clip-path"), ("pattern", "fill"), ("marker", "marker-start")] {
            let bomb = graph(tag, property: property) { i in
                let element = "<rect width='8' height='8' \(property)='url(#a\(i))'/>"
                return element + element
            }
            reject(bomb)
        }
        let chain = graph("mask", property: "mask", levels: 36) { "<rect mask='url(#a\($0))'/>" }
        reject(chain, "32")
        let benign = "<defs><mask id='safe'><rect width='8' height='8'/></mask></defs>"
        reject(benign + String(repeating: "<rect mask='url(#safe)'/>", count: 4097), "4096")
        let cycle = "<defs><mask id='a'><rect mask='url(#b)'/></mask><mask id='b'><rect mask='url(#c)'/></mask>" +
            "<mask id='c'><rect mask='url(#a)'/></mask></defs><rect mask='url(#a)'/>"
        _ = try checked(cycle)
        _ = try checked("<g id='a'><use href='#b'/></g><g id='b'><use href='#a'/></g>")
    }

    @Test func styleAndInheritanceCannotBypassResources() {
        let inline = graph("mask", property: "mask") { i in
            "<rect style=\"*mask:/*c*/url('#a\(i)')\"/><rect style='mask:url(#a\(i)) !important'/>"
        }
        reject(inline)
        reject(sub(inline))
        let inherited = graph("mask", property: "mask") { "<g mask='url(#a\($0))'><rect mask='inherit'/></g>" }
        reject(inherited)
        let rules = (0..<17).map { ".r\($0) { mask:url(#a\($0)); }" }.joined()
        let css = graph("mask", property: "mask") { "<rect class='r\($0)'/><rect class='r\($0)'/>" }
        reject("<style>\(rules)</style>" + css)
        let duplicates = (0..<17).map { "<mask id='a\($0)'/>" }.joined()
        let unknown = (0..<17).map { "<unknown id='a\($0)'/>" }.joined()
        reject("<defs>\(duplicates)</defs>\(inline)\(unknown)")
    }

    @Test func markerMidCountsImplicitAndPackedSegments() {
        let marker = "<defs><marker id='m'><rect width='1' height='1'/></marker></defs>"
        for path in [
            "M0 0" + String(repeating: " 1 2", count: 4100),
            "M.1.2" + String(repeating: " .1.2", count: 4100),
            "M0 0a1 1 0 011 1" + String(repeating: " 1 1 0 011 1", count: 1030),
        ] {
            reject(marker + "<path marker-mid='url(#m)' d='\(path)'/>")
        }
        let points = String(repeating: "1,2 ", count: 4100)
        reject(marker + "<polyline points='\(points)' marker='url(#m)'/>")
    }

    @Test func templateChainsFiltersAndSVG2References() {
        let chain = (0..<66).map { "<linearGradient id='g\($0)' href='#g\($0 + 1)'/>" }.joined()
        reject("<defs>\(chain)</defs>", "64")
        let styles = String(repeating: "blur(1px) ", count: 4100)
        reject("<rect filter='\(styles)'/>", "4096")
        var filters = "<defs><g id='safe'/><g id='r0'><rect/></g>"
        for i in 1...16 {
            filters += "<filter id='f\(i)'><feImage xlink:href='#safe' href='#r\(i - 1)'/>" +
                "<feImage href='#r\(i - 1)'/></filter><g id='r\(i)' filter='url(#f\(i))'><rect/></g>"
        }
        reject(filters + "</defs><rect filter='url(#f16)'/>")
        var patterns = "<defs><pattern id='a0'><rect/></pattern>"
        for i in 1...16 {
            patterns += "<pattern id='a\(i)' href='#p\(i)'/><pattern id='p\(i)'>" +
                "<rect fill='url(#a\(i - 1))'/><rect fill='url(#a\(i - 1))'/></pattern>"
        }
        reject(patterns + "</defs><rect fill='url(#a16)'/>")
    }

    @Test func cssSelectorCombinationsStylesAndInlineCloning() throws {
        let leaf = "<rect class='leaf' width='8' height='8'/>"
        func deep(_ depth: Int, selector: String) -> String {
            "<style>\(selector) {fill:lime}</style>" + String(repeating: "<g>", count: depth)
                + leaf + String(repeating: "</g>", count: depth)
        }
        reject(deep(10, selector: String(repeating: "g ", count: 10) + ".leaf"), "8")
        let expensive = deep(30, selector: String(repeating: "g ", count: 7) + ".leaf")
        reject(expensive, "4000000")
        reject(sub(expensive), "4000000")
        reject(deep(40, selector: String(repeating: "g > ", count: 33) + ".leaf"), "32")
        _ = try checked(deep(400, selector: ".root .leaf"))
        for css in [
            String(repeating: "/*x*/", count: 13_110),
            "rect {" + String(repeating: "fill:red;", count: 2060) + "}",
            String(repeating: ".a,", count: 199) + ".a{" + String(repeating: "fill:red;", count: 46) + "}",
            "rect {stroke-dasharray:" + String(repeating: "1 ", count: 4116) + "}",
            String(repeating: "@", count: 12_000), String(repeating: "{!}", count: 10_000),
        ] { reject("<style>\(css)</style>" + leaf) }
        let many = String(repeating: "fill:red;", count: 134)
        for raw in ["fill:" + String(repeating: "a", count: 4100), many,
                    "stroke-dasharray:" + String(repeating: "1 ", count: 270)] {
            reject("<rect style='\(raw)'/>")
        }
        reject("<rect xmlns:x='urn:other' x:style='fill:lime' style='\(many)'/>")
        let medium = String(repeating: "fill:red;", count: 100)
        let clones = String(repeating: "<use href='#r'/>", count: 500)
        reject("<defs><rect id='r' style='\(medium)'/></defs>" + clones)
    }

    @Test func textReferencesUseDepthAndSubdocumentLimits() throws {
        let label = String(repeating: "x", count: 32_768)
        let text = "<text id='a'>\(label)</text>"
        reject(text + "<text>" + String(repeating: "<tref href='#a'/>", count: 9) + "</text>", "tref")
        reject("<text>" + String(repeating: "<tref/>", count: 257) + "</text>", "tref")
        reject(text + "<g id='b'><text><tref href='#a'/></text></g>" + String(repeating: "<use href='#b'/>", count: 9))
        reject(sub(text + String(repeating: "<use href='#a'/>", count: 9)))
        var chain = "<defs><rect id='e0'/>"
        for i in 1...140 { chain += "<use id='e\(i)' href='#e\(i - 1)'/>" }
        chain += "</defs><use href='#e140'/>"
        _ = try checked(chain)
        reject(sub(chain), "128")
        let oversized = String(repeating: "x", count: 257 * 1024)
        reject(sub("<text>\(oversized)</text>"))
    }

    @Test func safeEntitiesAndExternalImages() throws {
        let raw = "<!DOCTYPE svg [<!ENTITY unused '" + String(repeating: "<g>", count: 600) +
            "'><!ENTITY label 'icon'>]>" + xml("<rect data-tag='&label; &amp; &#160;'/>")
        var count = 0
        let normalized = try ImageSVGSecurity.prepareSVGText(Data(raw.utf8), subCount: &count)
        #expect(!normalized.contains("DOCTYPE") && normalized.contains("icon"))
        let stripped = try checked("<image href='file:///tmp/image.png'/><image xlink:href='https://example.invalid/x.svg'/>")
        #expect(!stripped.contains("file:") && !stripped.contains("https:"))
        let markup = try checked("<style><![CDATA[rect { fill: green }]]></style><rect/>")
        #expect(markup.contains("fill: green"))
    }
}
