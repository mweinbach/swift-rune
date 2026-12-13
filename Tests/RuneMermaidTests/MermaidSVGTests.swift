import Foundation
import Testing
import Rune
@testable import RuneMermaid

@Suite("Mermaid SVG Export Tests")
struct MermaidSVGTests {
    private func parseViewBox(_ svg: String) -> [Float] {
        let needle = "viewBox=\""
        guard let startRange = svg.range(of: needle) else {
            Issue.record("viewBox missing")
            return []
        }
        guard let endIdx = svg[startRange.upperBound...].firstIndex(of: "\"") else {
            Issue.record("closing quote missing")
            return []
        }
        let nums = svg[startRange.upperBound..<endIdx]
            .split(whereSeparator: \.isWhitespace)
            .compactMap { Float($0) }
        #expect(nums.count == 4)
        return nums
    }

    private func assertStaticSafe(_ svg: String) {
        #expect(svg.hasPrefix("<svg xmlns=\"http://www.w3.org/2000/svg\""))
        #expect(svg.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("</svg>"))
        let lower = svg.lowercased()
        for forbidden in ["<script", "<image", "<foreignobject", "@font-face", "url(", "javascript:"] {
            #expect(!lower.contains(forbidden), "svg must not contain \(forbidden)")
        }
    }

    @Test("renderSvg emits framed card with paths, labels, and escaped title")
    func renderSvgEmitsFramedCardWithPathsLabelsAndTitle() {
        let src = "---\ntitle: Auth <Flow> & \"Check\"\n---\nflowchart LR\n  A[Start] --> B[End & Done]\n"
        let style = MermaidTheme.neutral(dark: false)
        guard let svg = renderSvg(src, style: style) else {
            Issue.record("supported flowchart renders to svg")
            return
        }
        assertStaticSafe(svg)

        let vb = parseViewBox(svg)
        #expect(vb.count == 4)
        #expect(vb[0] == 0.0 && vb[1] == 0.0)
        #expect(vb[2] > 40.0 && vb[3] > 40.0)

        #expect(svg.contains("<rect x=\"0.25\" y=\"0.25\""))
        #expect(svg.contains("rx=\"6\" ry=\"6\""))
        #expect(svg.contains("stroke-width=\"0.5\""))

        #expect(svg.contains("Auth &lt;Flow&gt; &amp; &quot;Check&quot;"))
        #expect(svg.contains(">Start</text>"))
        #expect(svg.contains(">End &amp; Done</text>"))
        #expect(svg.contains("<path d=\"M"))
        #expect(svg.contains("fill=\"none\" stroke="))
    }

    @Test("bare variant omits card frame and reduces viewBox by card padding")
    func bareVariantOmitsCardFrameAndReducesViewBox() {
        let src = "flowchart TD\n  A[One] --> B[Two]\n"
        let style = MermaidTheme.neutral(dark: false)
        guard let framed = renderSvg(src, style: style),
              let bare = renderSvgBare(src, style: style) else {
            Issue.record("framed and bare SVGs should render")
            return
        }
        assertStaticSafe(bare)
        #expect(framed.contains("<rect "))
        #expect(!bare.contains("<rect "))

        let fvb = parseViewBox(framed)
        let bvb = parseViewBox(bare)
        #expect(abs((fvb[2] - bvb[2]) - 32.0) < 0.25)
        #expect(abs((fvb[3] - bvb[3]) - 32.0) < 0.25)
    }

    @Test("Drawing and DrawingModel toSvg match renderSvg and preserve fitted scale")
    func drawingAndDrawingModelToSvgMatchRenderSvgAndPreserveFittedScale() {
        let src = "flowchart TD\n  Root --> A[Alpha Service] & B[Beta Gateway] & C[Gamma Router] & D[Delta Worker] & E[Epsilon Store]\n"
        var style = MermaidTheme.neutral(dark: false)
        style.maxWidth = 240.0
        style = style.minScale(0.2)

        guard let direct = renderSvg(src, style: style),
              let drawing: MermaidDrawing<Int> = renderDrawing(src, style: style, hover: .edges, color: style.text),
              let model = prepareDrawing(src, style: style, hover: .edges, color: style.text) else {
            Issue.record("expected drawing and model")
            return
        }

        let fromDrawing = drawing.toSvg()
        let fromModel = model.toSvg()
        #expect(fromDrawing == direct)
        #expect(fromModel == direct)
        #expect(drawing.toSvgBare() == model.toSvgBare())
        assertStaticSafe(fromDrawing)

        #expect(fromDrawing.contains("scale("))
        let vb = parseViewBox(fromDrawing)
        #expect(vb[2] <= style.maxWidth + 1.0)
    }

    @Test("multiline labels emit tspans with increasing baselines")
    func multilineLabelsEmitTspans() {
        let src = "flowchart TD\n  A[Line One<br/>Line Two<br/>Line Three]\n"
        let style = MermaidTheme.neutral(dark: false)
        guard let svg = renderSvg(src, style: style) else {
            Issue.record("renders multiline label")
            return
        }
        assertStaticSafe(svg)
        #expect(svg.contains("<tspan "))
        #expect(svg.contains(">Line One</tspan>"))
        #expect(svg.contains(">Line Two</tspan>"))
        #expect(svg.contains(">Line Three</tspan>"))
    }

    @Test("sequence, state, and pie diagrams serialize safely in light and dark themes")
    func sequenceStateAndPieDiagramsSerializeSafely() {
        let cases = [
            "sequenceDiagram\n  Alice->>Bob: Hello\n  Bob-->>Alice: Hi\n",
            "stateDiagram-v2\n  [*] --> Idle\n  Idle --> Active : start\n",
            "pie title Pets\n  \"Cats\" : 60\n  \"Dogs\" : 40\n",
        ]
        let light = MermaidTheme.neutral(dark: false)
        let dark = MermaidTheme.neutral(dark: true)
        for src in cases {
            guard let l = renderSvg(src, style: light),
                  let d = renderSvg(src, style: dark) else {
                Issue.record("svg failed for \(src)")
                continue
            }
            assertStaticSafe(l)
            assertStaticSafe(d)
            #expect(l.contains("<path ") && l.contains("<text "))
            #expect(l != d)
        }
    }

    @Test("unsupported or empty mermaid returns nil")
    func unsupportedOrEmptyMermaidReturnsNil() {
        let style = MermaidTheme.neutral(dark: false)
        #expect(renderSvg("", style: style) == nil)
        #expect(renderSvg("notADiagram\n  foo", style: style) == nil)
        #expect(renderSvgBare("unknownKind", style: style) == nil)
    }

    @Test("code labels serialize in monospace while prose stays sans")
    func codeLabelsSerializeInMonospace() {
        let style = MermaidTheme.neutral(dark: true)
        guard let code = renderSvg("flowchart LR\n  A[\"past = tokens.slice(0, i + 1)\"] --> B[\"weights = normalize(scores)\"]", style: style) else {
            Issue.record("code flowchart draws")
            return
        }
        #expect(code.contains("<tspan font-family=\"ui-monospace"))
        #expect(code.contains("past = tokens.slice(0, i + 1)"))

        guard let mixed = renderSvg("flowchart TD\n  A[\"reads `config.toml` first\"] --> B[environment.ts]", style: style) else {
            Issue.record("mixed flowchart draws")
            return
        }
        #expect(mixed.contains(">config.toml</tspan>") && !mixed.contains("`"))

        guard let prose = renderSvg("flowchart TD\n  A[Event arrives] -->|yes| B[Close stream]", style: style) else {
            Issue.record("prose flowchart draws")
            return
        }
        #expect(!prose.contains("monospace"))
    }

    @Test("fmtNum handles non-finite and extreme finite Floats without trapping")
    func fmtNumHandlesExtremeFloatsSafely() {
        func format(_ v: Float) -> String {
            var s = ""
            MermaidSVG.fmtNum(&s, v)
            return s
        }
        #expect(format(.nan) == "0")
        #expect(format(.infinity) == "0")
        #expect(format(-.infinity) == "0")
        #expect(format(-0.0) == "0")
        #expect(format(12.30) == "12.3")
        #expect(format(-0.05) == "-0.05")
        #expect(!format(Float.greatestFiniteMagnitude).isEmpty)
        #expect(format(-Float.greatestFiniteMagnitude).hasPrefix("-"))
    }
}

extension MermaidSVGTests {
    @Test func squareCapsSurviveMappingInkAndExport() throws {
        let ink = Color(r: 0.8, g: 0.1, b: 0.2, a: 0.5)
        let line = CanvasOp.stroke(points: [.zero, Vec2(20, 10)], closed: false, width: 2, cap: .square, color: ink)
        var drawing = Canvas()
        drawing.ops.append(line.mapped { Vec2($0.x + 1, $0.y + 2) })
        let style = DiagramStyle.neutral(dark: false)
        let scene = try #require(drawing.finish(scale: 1, paint: style))
        let shape = try #require(scene.pieces.first?.shapes.first)
        guard case .stroke(_, false, 2, .square, _) = shape.ops.first else {
            Issue.record("Expected a square-capped stroke after ink flattening")
            return
        }
        let svg = MermaidSVG.render(scene, paint: style, framed: false)
        #expect(svg.contains(#"stroke-linecap="square""#))
    }
}
