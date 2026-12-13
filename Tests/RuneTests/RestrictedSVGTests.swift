import Foundation
import Testing
@testable import Rune

@Suite("Restricted SVG admission")
struct RestrictedSVGTests {
    private func svg(_ inner: String, attrs: String = "") -> String {
        "<svg viewBox='0 0 16 16' \(attrs)>\(inner)</svg>"
    }

    @Test func diagnosticsIdentifyTheInputAndAttribute() throws {
        let xml = svg("<rect/>")
        let failures: [(String, SVGDiagnostic)] = [
            ("<?xml version=\"1.0?>" + xml, .init(.malformedXML, "unterminated XML declaration attribute")),
            ("<?xml version=1.0?>" + xml, .init(.disallowedProlog, "malformed XML declaration attribute")),
            (svg("<rect x='NaN'/>"),
             .init(.invalidValue, "non-finite number \"NaN\" in x on <rect>", element: "rect", attribute: "x")),
            (svg("<rect style='background:#abc'/>"),
             .init(.disallowedCSSProperty, "disallowed CSS property \"background\" in style on <rect>",
                   element: "rect", attribute: "background")),
            (svg("<rect stroke='#xxxx'/>"),
             .init(.invalidValue, "invalid hex color \"#xxxx\" in stroke on <rect>",
                   element: "rect", attribute: "stroke")),
            (svg("<rect transform='scale(1,2,3)'/>"),
             .init(.invalidValue, "invalid transform \"scale\" arguments on <rect>",
                   element: "rect", attribute: "transform")),
        ]
        for (source, expected) in failures {
            #expect(throws: expected) { try admitIconSVG(source) }
        }
        let normalized = try admitIconSVG(svg("<rect x='3pxpx' width='1'/>"))
        #expect(normalized.body == "<rect x=\"3\" width=\"1\"/>")
    }

    private func rejected(
        _ xml: String, _ kind: SVGDiagnosticKind, _ limits: SVGLimits = .defaultIcon,
        containing expected: String? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        do {
            _ = try sanitizeSVG(xml, limits: limits)
            Issue.record("Unexpected SVG admission for \(xml.prefix(96))", sourceLocation: sourceLocation)
        } catch let failure as SVGDiagnostic {
            #expect(failure.kind == kind, "\(failure) while reading \(xml.prefix(96))", sourceLocation: sourceLocation)
            if let expected { #expect(failure.message.contains(expected), sourceLocation: sourceLocation) }
        } catch {
            Issue.record("Unexpected SVG error \(error)", sourceLocation: sourceLocation)
        }
    }

    @Test func normalizedGeometryAndIdempotentMetadataRemoval() throws {
        let raw = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!-- comment -->
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="currentColor"
             stroke-width="2" data-slot="icon" aria-hidden="true">
          <title id="t" xml:space="preserve">Check &amp; done</title>
          <desc lang="en" data-x="b">Plain check icon</desc>
          <path d="M5 13l4 4L19 7" stroke-linecap="round" stroke-linejoin="round"/>
        </svg>
        """
        let icon = try admitIconSVG("\u{feff}" + raw)
        #expect(icon.view == 24)
        #expect(!icon.isColor && !icon.animated)
        #expect(icon.body == "<g fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\">" +
            "<path d=\"M5 13l4 4L19 7\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/></g>")
        let again = try admitIconSVG("<svg viewBox='0 0 24 24'>\(icon.body)</svg>")
        #expect(again == icon)
        let rect = try admitIconSvg("<svg viewBox='-10 2 20 10'><rect x='-10' y='2' width='20' height='10'/></svg>")
        #expect(rect.view == 20)
        #expect(rect.body.hasPrefix("<g transform=\"translate(10 3)\">") && rect.body.hasSuffix("</g>"))
        #expect(try admitIconSVG("<svg width='16px' height='16'><circle r='4'/></svg>").view == 16)
        #expect(try admitIconSVG("<svg width='100%' height='100%' viewBox='0 0 20 20'><line/></svg>").view == 20)
        rejected("<svg width='100%' height='100%'><circle r='4'/></svg>", .invalidValue)
        rejected("<svg viewBox='-4000 0 100 4000'><path d='M0 0'/></svg>", .limitExceeded)
        rejected(svg("<title xml:space='bogus'>text</title><rect/>"), .invalidValue)
    }

    @Test func canonicalPaintAndInlineStylePriority() throws {
        let color = try admitIconSVG(svg(
            "<circle cx='8' cy='8' r='6' fill='rgb(255, 0, 128)'/><rect stroke='rgba(16,32,48,0.5)'/>",
            attrs: "style='color: var(--icon-accent); overflow:visible'"
        ))
        #expect(color.isColor && !color.animated)
        #expect(color.body.contains("#ff0080") && color.body.contains("#10203080"))
        let a = "style='fill:#aaa;fill:#f00' fill='#0f0'"
        let b = "fill='#0f0' style='fill:#aaa;fill:#f00'"
        let plain = "<path d='M0 0h4'/>"
        for pair in [
            (svg(plain, attrs: a), svg(plain, attrs: b)),
            (svg("<g \(a)>\(plain)</g>"), svg("<g \(b)>\(plain)</g>")),
            (svg("<path d='M0 0h4' \(a)/>"), svg("<path d='M0 0h4' \(b)/>")),
        ] {
            let left = try admitIconSVG(pair.0)
            let right = try admitIconSVG(pair.1)
            #expect(left == right)
            #expect(left.body.components(separatedBy: "fill=").count == 2)
            #expect(left.body.contains("fill=\"#f00\""))
            #expect(try admitIconSVG(svg(left.body)) == left)
        }
        let visible = try admitIconSVG(svg("<rect display='none' style='display:inline'/>"))
        #expect(!visible.body.contains("display="))
        let tiny = try admitIconSVG(svg("<circle cx='1e-40' cy='0' r='1'/>"))
        #expect(tiny.body.contains("1e-40") && tiny.body.utf8.count < 48)
    }

    @Test func animationValuesClocksAndCounts() throws {
        let raw = svg("""
        <g><circle cx="12" cy="12" r="8" fill="none" stroke="currentColor" stroke-dasharray="4 4">
          <animate values="2 6;6 2" attributeName="stroke-dasharray" dur="1.2s" repeatCount="indefinite"/>
          <set attributeName="opacity" to="0.5" begin="100ms" dur="indefinite"/>
        </circle>
        <animateTransform attributeName="transform" type="rotate" from="0 12 12" to="360 12 12" dur="1s"
            repeatCount="indefinite" keyTimes="0;1" calcMode="spline" keySplines="0.2 0 0.8 1"/></g>
        """)
        let icon = try admitIconSVG(raw)
        #expect(icon.animated && !icon.isColor)
        #expect(icon.body.contains("begin=\"0.1s\""))
        #expect(try admitIconSVG(svg(icon.body)) == icon)
        rejected(raw, .limitExceeded, SVGLimits(maxAnimations: 2))
        rejected(raw, .limitExceeded, SVGLimits(maxKeyframes: 1))
        rejected(raw, .limitExceeded, SVGLimits(maxDashEntries: 1))
        for value in ["0s", "15ms", "61min", "1.1h"] {
            rejected(svg("<circle><animate attributeName='cx' to='2' dur='\(value)'/></circle>"), .limitExceeded)
        }
        rejected(svg("<circle><animate attributeName='href' to='2' dur='1s'/></circle>"), .disallowedAttribute)
        rejected(svg("<animate attributeName='opacity' to='1' dur='1s'/>"), .invalidValue)
        rejected(svg("<path d='M0 0'><animate attributeName='opacity' to='1' dur='1s'><rect/></animate></path>"), .disallowedElement)
        rejected(svg("<circle><animate attributeName='cx' values='1;3' keySplines='0 1 2 1' dur='10s'/></circle>"), .invalidValue)
        rejected(svg("<rect stroke-dasharray='0.01 0.01'/>"), .invalidValue)
    }

    @Test func strictPreambleEntitiesAndMarkup() {
        let valid = svg("<rect/>")
        rejected("", .empty)
        for control in ["\0", "\u{7}"] { rejected(svg(control + "<rect/>"), .malformedXML) }
        for prefix in [
            "<!DOCTYPE svg>", "<!DOCTYPE svg [<!ENTITY x 'x'><!ENTITY y '&x;&x;'>]>", "<!ENTITY x 'y'>",
            "<?xml-stylesheet type='text/xsl' href='https://example.invalid/style'?>", "<?xml-model href='x'?>",
            "<?php echo 1 ?>", "<?xml version='1.0'?><?xml version='1.0'?>", "<!-- x --><?xml version='1.0'?>",
            "<?xml version='1.0' href='x'?>", "<?xml encoding='UTF-8'?>", "<?xml version='2.1'?>",
        ] { rejected(prefix + valid, .disallowedProlog) }
        for item in ["<?xml version='1.0'?>", "<![CDATA[<script/>]]>"] {
            rejected(svg(item + "<rect/>"), .disallowedProlog)
        }
        for entity in ["&x;", "&#106;avascript:", "&#x6a;avascript:"] {
            rejected(svg("<rect aria-label='\(entity)'/>"), .disallowedEntity)
            rejected(svg("<title>\(entity)</title><rect/>"), .disallowedEntity)
        }
        for bad in [
            "<path a\">b\">", "<>", "</>", "<!-- unterminated", "<!-- bad -- comment -->" + valid,
            "<?xml version='1.0'", svg("<path d=M0 0/>"), svg("<path 'x'/>"), svg("<path d='M0<0'/>"),
            svg("<path / d='M0 0'/>"), svg("<g><path d='M0 0'/>"), valid + "<path d='M0 0'/>",
            svg("<path d='M0 0' d='M1 1'/>"), svg("<pa<!--x-->th d='M0 0'/>"), svg("<path <!--x--> d='M0 0'/>"),
            svg("<path d='M0<!--x-->0'/>"), svg("<path d='M0 0'fill='none'/>"),
        ] { rejected(bad, .malformedXML) }
        rejected(svg(""), .invalidValue)
    }

    @Test func foreignElementsAndObfuscatedReferences() {
        for name in [
            "script", "SCRIPT", "svg:script", "svg:svg", "foreignObject", "iframe", "xhtml:iframe", "object", "embed",
            "image", "use", "style", "filter", "mask", "clipPath", "svg",
        ] { rejected(svg("<\(name)/><rect/>"), .disallowedElement) }
        for key in [
            "onload", "ONCLICK", "svg:onload", "xlink:href", "href", "src", "data", "filter", "clip-path",
            "mask", "marker-end",
        ] { rejected(svg("<path d='M0 0' \(key)='none'/>"), .disallowedAttribute) }
        for value in [
            "url(#grad)", "u r l (https://example.invalid)", "javascript:alert(1)", "java\tscript:alert(1)",
            "vbscript:alert(1)", "data:image/svg+xml;base64,AA==", "http://example.invalid", "file:///tmp",
            "expression(alert(1))", "@import stylesheet", "Blob:test",
        ] { rejected(svg("<rect aria-label='\(value)'/>"), .disallowedReference) }
        for style in ["fill: \\75rl(#x)", "position:fixed", "fill: /*URL*/red"] {
            rejected(svg("<rect style='\(style)'/>"), .disallowedCSSProperty)
        }
        rejected(svg("<title><rect/></title>"), .disallowedElement)
        rejected(svg("<desc unknown='x'>d</desc><rect/>"), .disallowedAttribute)
        rejected(svg("<title onclick='test'>x</title><rect/>"), .disallowedAttribute)
        rejected(svg("<path d='M0 0'><rect/></path>"), .disallowedElement)
    }

    @Test func customLimitsAndWrapperAccounting() {
        let limits = SVGLimits(
            maxSVGBytes: 200, maxDepth: 3, maxElements: 4, maxShapes: 2, maxLayers: 1, maxAnimations: 1,
            maxAttrsPerTag: 3, maxPathBytes: 16, maxPathCommands: 3, maxTransformOps: 2
        )
        for (body, reason) in [
            ("<path d='M0 0" + String(repeating: " ", count: 200) + "'/>", "byte limit"),
            ("<g><g><g><rect/></g></g></g>", "depth limit"),
            ("<g/><g/><g/><rect/>", "element limit"),
            ("<rect/><rect/><rect/>", "shape limit"),
            ("<g opacity='0.5'><g opacity='0.5'><rect/></g></g>", "opacity layer limit"),
            ("<rect x='1' y='1' width='2' height='2'/>", "too many attributes"),
            ("<path d='M0 0 L10 10 L20 20'/>", "path data exceeds"),
            ("<path d='M0 0L1 1L2 2Z'/>", "command limit"),
            ("<path d='M0 0' transform='translate(1) scale(2) rotate(3)'/>", "too many transform"),
        ] { rejected(svg(body), .limitExceeded, limits, containing: reason) }
        rejected(svg("<rect width='10' height='10'/>"), .limitExceeded, SVGLimits(maxOutputBytes: 16))
        rejected(svg("<g><rect/></g>", attrs: "fill='none'"), .limitExceeded, SVGLimits(maxDepth: 2))
        rejected(svg("<g opacity='.5'><rect/></g>", attrs: "opacity='.5'"), .limitExceeded, SVGLimits(maxLayers: 1))
        rejected(svg("<path d='M0 0 1 1 2 2 3 3'/>"), .limitExceeded, SVGLimits(maxPathCommands: 3))
    }

    @Test func pathGrammarAndTransformAccumulation() throws {
        for valid in ["M0 0 a 5 5 0 015 5", "M.5.5L1-2 3 4z", "M0 8 Q4 2 8 8 T16 8", "M0 0 h1 v1 S2 2 3 4"] {
            _ = try admitIconSVG(svg("<path d='\(valid)'/>"))
        }
        for d in ["L1 1", "M0 0 a 5 5 0 2 0 5 5", "M0 0 Z 1 1", "M0 0 L1e 2"] {
            rejected(svg("<path d='\(d)'/>"), .invalidValue)
        }
        for d in [
            "M0 0 L9e9 0", "M0 0 L1e9999999999 0", "M0 0 l3000 0 l3000 0", "M2000 0 c3000 0 0 0 1 0",
            "M0 0 Q1000 0 1500 0 T0 0 T1500 0 T0 0",
        ] { rejected(svg("<path d='\(d)'/>"), .limitExceeded) }
        rejected(svg("<polyline points='1e38 0 1 1'/>"), .limitExceeded)
        rejected(svg("<path d='M0 0h4' transform='scale(64) scale(64) scale(0.001)'/>"), .limitExceeded)
        rejected(svg("<g transform='scale(32)'><g transform='scale(32)'><rect/></g></g>"), .limitExceeded)
        _ = try admitIconSVG(svg("<g transform='scale(32)'><rect/></g><g transform='scale(32)'><rect/></g>"))
    }
}
