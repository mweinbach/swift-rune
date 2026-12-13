import Foundation
import Testing
@testable import Rune

@Suite("HTML export of grids, paint, accessibility and authored text")
struct HTMLExportStyleTests {
    typealias Decl = ExportNode.Declaration

    @Test func inlineMetricsAndTracking() {
        var label: El<Void> = text("aβcd")
        label.textStyle.family = .systemMono
        label.textStyle.monoTabColumns = 8
        label.textStyle.pretty = true
        label.textStyle.size = 16
        label.textStyle.lineHeight = 24
        label.textStyle.lineHeightMode = .fontMetrics
        label.textStyle.spanStyles = [
            SpanStyle(0, 5).letterSpacing(1.25).baselineOffset(2),
            SpanStyle(0, 1).lineHeightMode(.relative),
            SpanStyle(1, 3).baselineOffset(-1).expandLineHeight().lineHeightMode(.absolute),
            SpanStyle(3, 4).lineHeightMode(.topAligned).baselineOffset(0),
            SpanStyle(4, 5).lineHeightMode(.fontMetrics).baselineOffset(0).letterSpacing(0)
        ]
        var d: [Decl] = []
        HTMLCSSExporter.text(label, into: &d)
        #expect(d.contains(.init("line-height", "normal")))
        #expect(d.contains(.init("text-wrap-style", "pretty")))
        #expect(d.contains(.init("tab-size", "8")))
        let result = HTMLCSSExporter.textHTML(label)
        #expect(result.contains(#"line-height:1.5;letter-spacing:1.25px;vertical-align:2px;line-height:0">a<"#))
        #expect(result.contains(#"line-height:24px;letter-spacing:1.25px;vertical-align:-1px">β<"#))
        #expect(result.contains(#"line-height:24px;vertical-align:top;letter-spacing:1.25px">c<"#))
        #expect(result.contains(#"line-height:normal;letter-spacing:0">d<"#))
        d.removeAll()
        let faded = label.clipFadeX(10).clipFadeWhileMoving()
        HTMLCSSExporter.paint(faded, size: (120, 24), reducedTransparency: false, into: &d)
        #expect(!d.contains { $0.property.contains("mask") })
        #expect(d.contains(.init("overflow-x", "clip")))
    }

    @Test func safeLinksAndFonts() throws {
        let bad = ["javascript:alert(1)", "vbscript:msgbox(1)", "data:text/html,payload", "//evil.example"]
        let runtime = Runtime<Void>(state: (), viewport: Vec2(480, 640)) { _, _ in
            var column = El<Void>().wFull()
            for href in bad {
                column = column.child(text("Unsafe").href(href))
            }
            return column.child(text("Guide").href("docs/start"))
        }
        ToolingHTML.settle(runtime)
        let nodes = runtime.exportHTMLNodes()
        let safe = try #require(nodes.first { $0.inner == "Guide" })
        #expect(safe.tag == "a")
        #expect(safe.attrs.contains("href=\"docs/start\""))
        #expect(nodes.filter { $0.tag == "a" }.count == 1)
        for href in bad {
            #expect(nodes.allSatisfy { !$0.attrs.contains(href) })
            let link: El<Void> = text("Unsafe").link(TextLink(0..<6, id: "docs/start", href: href))
            #expect(HTMLCSSExporter.textHTML(link) == "Unsafe")
            let custom: El<Void> = text("Unsafe").htmlLink(0..<6, href)
            #expect(HTMLCSSExporter.textHTML(custom) == "Unsafe")
        }
        var label: El<Void> = text("Inter")
        label.textStyle.family = .custom("Bad\";\\}\nbody{color:red}</style>")
        var css: [Decl] = []
        HTMLCSSExporter.text(label, into: &css)
        let family = try #require(css.first { $0.property == "font-family" })
        #expect(family.value == "\"Badbodycolor:red/style\"")
        #expect(HTMLCSSExporter.safeFamily("Inter") == "\"Inter\"")
        #expect(HTMLCSSExporter.safeFamily("{}") == "var(--rune-sans)")
    }

    @Test func authoredUTF8StaysInDocument() {
        let code: El<Void> = rich([
            TextSpan("see \u{202f}"), TextSpan("straße", weight: 600), TextSpan("\u{202f} docs")
        ]).textCase(.uppercase).uncopied(4..<7).uncopied(14..<17)
            .link(TextLink(18..<22, id: "docs", href: "https://example.com/docs"))
        let html = HTMLCSSExporter.textHTML(code)
        #expect(html == #"see <span style="font-weight:600">straße</span> <a href="https://example.com/docs">docs</a>"#)
        var css: [Decl] = []
        HTMLCSSExporter.text(code, into: &css)
        #expect(css.contains(.init("text-transform", "uppercase")))

        let image = InlineImage(pixels: Pixels(), width: 20, ascent: 16, descent: 4, label: "A & B")
        let withImage: El<Void> = text("1xy2").inlineImage(1..<3, image)
            .link(TextLink(0..<4, id: "/read")).noWrapRange(0..<4)
            .textDecoration(.underline(2..<4).wavy())
        let imageHTML = HTMLCSSExporter.textHTML(withImage)
        #expect(imageHTML.hasPrefix(#"<a href="/read"><span style="white-space:pre">1A &amp; B"#))
        #expect(imageHTML.components(separatedBy: "A &amp; B").count == 2)
        #expect(imageHTML.hasSuffix("2</span></span></a>"))
    }

    @Test func rangeDecorationsAndCodePadding() {
        let line: El<Void> = rich([TextSpan("code", background: .black, monospace: true, underline: true, pad: 6)])
            .textDecorations([
                .underline(0..<4).thickness(2).offset(3).color(.white),
                .strikethrough(0..<4).dashed(),
                .overline(0..<4).wavy(),
            ])
        let html = HTMLCSSExporter.textHTML(line)
        for value in ["padding:0 6px", "text-decoration-line:underline overline line-through",
                      "text-decoration-style:wavy", "text-decoration-color:#ffffff",
                      "text-decoration-thickness:2px", "text-underline-offset:3px"] {
            #expect(html.contains(value))
        }
    }

    @Test func gridTracksPlacementAndTinyFlexFactors() {
        let fit = El<Void>().autoFitColumns(180.5).gridAutoFlow(.columnDense).justifyItems(.center)
        let layout = HTMLCSSExporter.layout(fit.layout, root: false)
        #expect(layout.contains(.init("display", "grid")))
        #expect(layout.contains(.init("grid-template-columns", "repeat(auto-fit,minmax(180.5px,1fr))")))
        let repeated = HTMLCSSExporter.layout(fit.autoFillRows(42.5).layout, root: false)
        #expect(repeated.contains(.init("grid-template-rows", "repeat(auto-fill,minmax(42.5px,1fr))")))
        #expect(layout.contains(.init("grid-auto-flow", "column dense")))
        #expect(layout.contains(.init("justify-items", "center")))
        let grid = El<Void>().gridTemplateColumns([.minContent, .fitContent(90), .minmax(.px(80), .fr(1))])
            .gridTemplateRows([.percent(0.25), .auto, .maxContent])
        let tracks = HTMLCSSExporter.layout(grid.layout, root: false)
        #expect(tracks.contains(.init("grid-template-columns", "min-content fit-content(90px) minmax(80px,1fr)")))
        #expect(tracks.contains(.init("grid-template-rows", "25% auto max-content")))
        var item = El<Void>().gridColumn(.lineSpan(1, 2)).gridRow(.lineSpan(2, 3)).justifySelf(.end)
        item.layout.flexShrink = 0.001
        let placement = HTMLCSSExporter.layout(item.layout, root: false)
        #expect(placement.contains(.init("grid-column", "1 / span 2")))
        #expect(placement.contains(.init("grid-row", "2 / span 3")))
        #expect(placement.contains(.init("justify-self", "end")))
        #expect(placement.contains(.init("flex-shrink", "0.001")))
    }

    @Test func paintAndImageModes() throws {
        let pixels = Pixels()
        pixels.setSourceURL("tile.png")
        let tiled = El<Void>().pixelsTile(pixels, tile: [24, 32]).imageFilter(.nearest)
            .clipFadeX(7).backdropBlur(8).slant(.pi / 4)
        var declarations: [Decl] = []
        HTMLCSSExporter.paint(tiled, size: (100, 20), reducedTransparency: true, into: &declarations)
        #expect(declarations.contains(.init("background", #"url("tile.png") 0 0 / 24px 32px repeat"#)))
        #expect(declarations.contains(.init("image-rendering", "pixelated")))
        #expect(declarations.contains(.init("overflow-x", "clip")))
        #expect(declarations.contains(.init("overflow-y", "visible")))
        #expect(declarations.contains(.init("mask-clip", "no-clip")))
        #expect(!declarations.contains { $0.property == "backdrop-filter" })
        #expect(declarations.contains(.init("clip-path", "polygon(20px 0,100% 0,calc(100% - 20px) 100%,0 100%)")))

        let runtime = Runtime<Void>(state: (), viewport: Vec2(320, 400)) { _, _ in
            col().wFull()
                .child(tiled.size(80, 80))
                .child(el().webImageFit("photo.png", .fill).imageFilter(.nearest).size(44, 22))
                .child(el().role(.list).listStart(3).current(.step).roleDescription("Steps").size(100, 40))
        }
        ToolingHTML.settle(runtime)
        let nodes = runtime.exportHTMLNodes()
        let image = try #require(nodes.first { $0.tag == "img" })
        #expect(nodes.filter { $0.tag == "img" }.count == 1)
        #expect(image.attrs.contains("src=\"photo.png\""))
        #expect(image.decls.contains(.init("object-fit", "cover")))
        #expect(image.decls.contains(.init("image-rendering", "pixelated")))
        let list = try #require(nodes.first { $0.tag == "ol" })
        #expect(list.attrs.contains("start=\"3\""))
        #expect(list.attrs.contains("aria-current=\"step\""))
        #expect(list.attrs.contains("aria-roledescription=\"Steps\""))
    }

    @Test func svgGeometryAndStylesAreResolvedPerOperation() {
        let ramp = ShapeGradient.linearAngle(.pi / 2, [(0, Color.black), (1, Color.white)])
        let stroke = StrokeStyle(cap: .square, join: .miter, miterLimit: 7, dashArray: [4, 3], dashOffset: -2)
        let shape = Shape().roundedRectCornersGradient([10, 20, 80, 40], radii: [50, 10, 30, 0], gradient: ramp)
            .strokeStyled([Vec2(0, 0), Vec2(4, 4)], width: 2, style: stroke, color: .white)
        let svg = HTMLCSSExporter.svg(shape, size: (100, 80))
        #expect(svg.contains(#"gradientUnits="userSpaceOnUse" x1="10" y1="40" x2="90" y2="40""#))
        #expect(svg.contains("M50,20 H82 A8,8,0,0,1,90,28"))
        #expect(svg.contains(#"stroke-linecap="square" stroke-linejoin="miter" stroke-miterlimit="7""#))
        #expect(svg.contains(#"stroke-dasharray="4 3" stroke-dashoffset="-2""#))
        #expect(!svg.contains("crispEdges"))
    }
}
