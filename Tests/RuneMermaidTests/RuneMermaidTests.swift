import Foundation
import Testing
import Rune
@testable import RuneMermaid

@Suite("RuneMermaid Core Tests")
struct RuneMermaidCoreTests {
    @Test("clean turns markup into plain text")
    func cleanTurnsMarkupIntoText() {
        #expect(clean("a<br>b<br/>c<BR />d\\ne") == "a\nb\nc\nd\ne")
        #expect(clean("#quot;hi#quot; &amp; &lt;3 &apos;ok&apos;") == "\"hi\" & <3 'ok'")
        #expect(clean("`**md**`") == "**md**")
        #expect(clean("# not an entity & also not") == "# not an entity & also not")
        #expect(cleanQuoted(" \"capuchin ≈ Cappuccino\" ") == "capuchin ≈ Cappuccino")
    }

    @Test("unsupported diagram types and garbage are rejected")
    func unsupportedDiagramTypes() {
        for src in ["", "kanban\n  Todo", "pie title Pets", "gantt\ntitle x", "erDiagram", "hello", "%% only a comment"] {
            #expect(!canRenderMermaid(src), "Should not render: \(src)")
        }

        let parsed = testScene("---\ntitle: Hi\n---\ngraph TD\nA-->B", paint: MermaidTheme.neutral(dark: true))
        #expect(parsed != nil)
        #expect(parsed?.title == "Hi")

        #expect(canRenderMermaid("%%{\n  init: {'theme': 'dark'}\n}%%\nflowchart LR\nA-->B"))
        #expect(canRenderMermaid("stateDiagram-v2\n[*] --> Idle\nIdle --> [*]"))
        #expect(canRenderMermaid("classDiagram\nA <|-- B"))
        #expect(canRenderMermaid("flowchart TD\n  A[Runtime&lt;S&gt;] --> B[a; b]; B --> C"))
    }

    @Test("node stroke width reads mermaid px")
    func nodeStrokeWidthReadsMermaidPx() {
        #expect(parseStyleProps("stroke:#333,stroke-width:2px").width == 2.0)
        #expect(parseStyleProps("stroke-width:4").width == 4.0)
        #expect(parseStyleProps("stroke-width:wide").width == nil)
    }

    @Test("node style keeps contrast in dark and light themes")
    func nodeStyleKeepsContrast() {
        let pastel = parseStyleProps("fill:#dcf5dc,stroke:#333")
        for dark in [true, false] {
            let style = MermaidTheme.neutral(dark: dark)
            let (fill, _, text) = pastel.resolve(against: style)
            let diff = abs(fill.toOKLab()[0] - text.toOKLab()[0])
            #expect(diff > 0.45)
        }
        #expect(parseColorSpec("rgb(30, 60, 90)") != nil)
        #expect(parseColorSpec("lightgreen") != nil)
    }

    @Test("dashes cover the line in on-off runs")
    func dashesCoverTheLine() {
        var c = Canvas()
        c.dashed([Vec2(0, 0), Vec2(10, 0), Vec2(10, 10)], width: 1.0, color: .white, on: 3.0, off: 1.0)
        let dashes: [[Vec2]] = c.ops.compactMap { op in
            if case let .stroke(points, _, _, _, _) = op { return points }
            return nil
        }
        #expect(dashes.count == 5)
        #expect(dashes[0].first == Vec2(0, 0))
        let corner = dashes[2]
        #expect(corner.count == 3)
        #expect(CanvasMath.dist(corner[0], Vec2(8, 0)) < 1e-4)
        #expect(CanvasMath.dist(corner[1], Vec2(10, 0)) < 1e-4)
        #expect(CanvasMath.dist(corner[2], Vec2(10, 1)) < 1e-4)
    }

    @Test("smooth passes through its points")
    func smoothPassesThroughPoints() {
        let pts = [Vec2(0, 0), Vec2(20, 40), Vec2(0, 80)]
        let curve = CanvasMath.smooth(pts)
        #expect(curve.first == pts[0])
        #expect(curve.last == pts[2])
        #expect(curve.contains { CanvasMath.dist($0, pts[1]) < 0.01 })
    }

    private func testScene(_ src: String, paint: MermaidTheme = .neutral(dark: true), hover: (MermaidHover, Color)? = nil) -> MermaidScene? {
        guard let parsed = MermaidParser.parse(src) else { return nil }
        return renderScene(parsed, theme: paint, hover: hover)?.withTitle(parsed.title)
    }

    @Test("deep subgraphs fall back cleanly")
    func deepSubgraphsFallBack() {
        let s5000 = "graph TD\n" + String(repeating: "subgraph s\n", count: 5000) + "A\n" + String(repeating: "end\n", count: 5000)
        #expect(testScene(s5000) == nil)
        let s9 = "graph TD\n" + String(repeating: "subgraph s\n", count: 9) + "A\n" + String(repeating: "end\n", count: 9)
        #expect(testScene(s9) == nil)
        let s8 = "graph TD\n" + String(repeating: "subgraph s\n", count: 8) + "A\n" + String(repeating: "end\n", count: 8)
        #expect(testScene(s8) != nil)
    }

    @Test("huge cross product falls back before being built")
    func hugeCrossProductFallsBack() {
        func ids(_ prefix: String, _ n: Int) -> String {
            (1...n).map { "\(prefix)\($0)" }.joined(separator: " & ")
        }
        #expect(testScene("graph TD\n\(ids("A", 500)) --> \(ids("B", 500))") == nil)
        #expect(testScene("graph TD\n\(ids("A", 5000))") == nil)
        #expect(testScene("graph TD\n\(ids("A", 10)) --> \(ids("B", 10))") != nil)
    }

    @Test("huge dash count draws at longest link")
    func hugeDashCountDrawsAtLongestLink() {
        let longest = testScene("graph TD\nA \(String(repeating: "-", count: 10_000))> B")!
        let eight = testScene("graph TD\nA \(String(repeating: "-", count: 9))> B")!
        #expect(longest.size == eight.size)
    }

    @Test("minScale zero fits any width")
    func minScaleZeroFitsAnyWidth() {
        let wideSeq = """
        sequenceDiagram
          autonumber
          participant B as Browser on a laptop
          participant E as Edge cache in front
          participant A as Auth service cluster
          participant P as Payments API server
          participant W as Billing worker pool
          participant S as Search index shard
          participant L as Long-running audit log
          B->>E: a request arrives at the edge
          E->>A: is this session token still valid?
          A-->>E: yes, here is the account scope
          E->>P: forward the call with its scope
          P->>W: enqueue the invoice with the scope
          W->>S: index the invoice
          S-->>W: ok
          W->>L: record the change
          W-->>P: done
          P-->>E: the response
        """
        var narrow = MermaidTheme.neutral(dark: true)
        narrow.maxWidth = 420.0
        let room = narrow.maxWidth - CanvasConstants.cardPad * 2.0
        let floored = testScene(wideSeq, paint: narrow)!
        #expect(abs(floored.scale - 0.75) < 1e-4)
        #expect(floored.size.x > room)

        let fits = testScene(wideSeq, paint: narrow.minScale(0.0))!
        #expect(fits.size.x <= room + 2.01)
        #expect(fits.scale < 0.75)
        #expect(abs(fits.full.y * fits.scale - fits.size.y) < 0.01)

        var roomy = narrow.minScale(0.0)
        roomy.maxWidth = 4000.0
        #expect(testScene(wideSeq, paint: roomy)?.scale == 1.0)
    }

    @Test("drawing and renderMermaid produce valid Rune El trees")
    func drawingAndRenderMermaid() {
        var roomy = MermaidTheme.neutral(dark: true)
        roomy.maxWidth = 4000.0
        let wideSeq = """
        sequenceDiagram
          autonumber
          participant B as Browser on a laptop
          participant E as Edge cache in front
          participant A as Auth service cluster
          participant P as Payments API server
          participant W as Billing worker pool
          participant S as Search index shard
          participant L as Long-running audit log
          B->>E: a request arrives at the edge
          E->>A: is this session token still valid?
          A-->>E: yes, here is the account scope
          E->>P: forward the call with its scope
          P->>W: enqueue the invoice with the scope
          W->>S: index the invoice
          S-->>W: ok
          W->>L: record the change
          W-->>P: done
          P-->>E: the response
        """
        let full = testScene(wideSeq, paint: roomy)!
        let d: MermaidDrawing<Int> = renderMermaidDrawing(wideSeq, theme: roomy)!
        #expect(d.size == full.size)

        let titledSrc = "---\ntitle: Checkout\n---\n\(wideSeq)"
        let t: MermaidDrawing<Int> = renderMermaidDrawing(titledSrc, theme: roomy)!
        #expect(t.size.y > d.size.y + 20.0 && t.size.x >= d.size.x)

        let el: El<Int>? = renderMermaid(titledSrc, theme: roomy, hover: (.edges, roomy.text))
        #expect(el != nil)
    }

    private func chainSrc(_ nodes: Int) -> String {
        var s = "flowchart TD\n"
        for i in 0..<max(0, nodes - 1) {
            s += "  N\(i) --> N\(i + 1)\n"
        }
        return s
    }

    @Test("maxItems defaults to 400 and opts in to larger flowcharts")
    func maxItemsDefaultsTo400AndOptsIn() {
        // 210 nodes + 209 edges = 419 items
        let chain210 = chainSrc(210)
        let def = MermaidTheme.neutral(dark: false)
        let raised = def.maxItems(1_000)
        #expect(!supportedMermaid(chain210))
        #expect(!supportedWith(chain210, style: def))
        #expect((render(chain210, style: def) as El<Int>?) == nil)
        #expect(supportedWith(chain210, style: raised))
        #expect((render(chain210, style: raised) as El<Int>?) != nil)

        // 500-edge flowchart (501 nodes + 500 edges = 1,001 items)
        let chain501 = chainSrc(501)
        let big = def.maxItems(1_200)
        #expect((render(chain501, style: def) as El<Int>?) == nil)
        #expect(supportedWith(chain501, style: big))
        #expect((render(chain501, style: big) as El<Int>?) != nil)

        // Denser 500-edge layered DAG (250 nodes + 500 edges = 750 items)
        var dag = "flowchart TD\n"
        var edges = 0
        for l in 0..<24 {
            for w in 0..<10 {
                if edges >= 500 { break }
                let u = l * 10 + w
                dag += "  N\(u) --> N\((l + 1) * 10 + w)\n"
                edges += 1
                if edges < 500 {
                    dag += "  N\(u) -->|e\(edges)| N\((l + 1) * 10 + ((w + 1) % 10))\n"
                    edges += 1
                }
            }
        }
        #expect((render(dag, style: def) as El<Int>?) == nil)
        #expect((render(dag, style: big) as El<Int>?) != nil)
    }

    @Test("maxItems clamps bounds, ignores directives, and keys scene cache")
    func maxItemsClampsBoundsIgnoresDirectivesAndKeysSceneCache() {
        let def = MermaidTheme.neutral(dark: true)
        #expect(def.maxItems(0).hashValue == def.maxItems(1).hashValue)
        #expect(def.maxItems(MermaidLimits.maxItemsCeiling).hashValue == def.maxItems(100_000).hashValue)
        #expect(def.hashValue != def.maxItems(1_000).hashValue)

        let tiny = def.maxItems(0)
        #expect(supportedWith("flowchart TD\n  A", style: tiny))
        #expect(!supportedWith("flowchart TD\n  A --> B", style: tiny))

        let over = def.maxItems(100_000)
        #expect(supportedWith(chainSrc(750), style: over))
        #expect(!supportedWith(chainSrc(751), style: over))

        let directed = """
        %%{init: {"maxEdges": 5000, "maxItems": 5000}}%%
        ---
        maxEdges: 5000
        ---
        \(chainSrc(210))
        """
        #expect(!supportedMermaid(directed))
        #expect((render(directed, style: def) as El<Int>?) == nil)
        #expect((render(directed, style: def.maxItems(1_000)) as El<Int>?) != nil)

        let src = chainSrc(210)
        #expect((try? MermaidScenes.built(src, theme: def, hover: nil, prev: nil).result.get()) == nil)
        #expect((try? MermaidScenes.built(src, theme: def.maxItems(1_000), hover: nil, prev: nil).result.get()) != nil)
        #expect((try? MermaidScenes.built(src, theme: def, hover: nil, prev: nil).result.get()) == nil)
    }

    @Test("maxItems preserves dummy and depth bounds and applies across diagram types")
    func maxItemsPreservesDummyAndDepthBoundsAndAppliesAcrossTypes() {
        let high = MermaidTheme.neutral(dark: true).maxItems(MermaidLimits.maxItemsCeiling)

        var tangled = ["graph LR"]
        for i in 0..<130 {
            tangled.append("N\(i) --> N\((i * 7 + 1) % 130) & N\((i * 13 + 5) % 130)")
        }
        let tangledSrc = tangled.joined(separator: "\n")
        #expect(supportedWith(tangledSrc, style: high))
        #expect((try? tryRenderScene(tangledSrc, theme: high, hover: nil).get()) == nil)

        let deep = "graph TD\n\(String(repeating: "subgraph s\n", count: 9))A\n\(String(repeating: "end\n", count: 9))"
        #expect(!supportedWith(deep, style: high))

        let seq = "sequenceDiagram\n" + (0..<450).map { "  A->>B: m\($0)" }.joined(separator: "\n")
        let pie = "pie\n" + (0..<450).map { "  \"s\($0)\" : 1" }.joined(separator: "\n")
        let state = "stateDiagram-v2\n" + (0..<220).map { "  S\($0) --> S\($0 + 1)" }.joined(separator: "\n")
        let cls = "classDiagram\n" + (0..<220).map { "  C\($0) --> C\($0 + 1)" }.joined(separator: "\n")
        let er = "erDiagram\n" + (0..<220).map { "  E\($0) ||--o{ E\($0 + 1) : r" }.joined(separator: "\n")
        let gantt = "gantt\n" + (0..<450).map { "  T\($0) :2024-01-01, 1d" }.joined(separator: "\n")
        let mindmap = "mindmap\nroot\n" + (0..<450).map { "  n\($0)" }.joined(separator: "\n")
        let xy = "xychart-beta\n  bar [" + Array(repeating: "1", count: 450).joined(separator: ", ") + "]"
        for src in [seq, pie, state, cls, er, gantt, mindmap, xy] {
            #expect(!supportedMermaid(src), "default 400 rejects \(src.prefix(20))")
            #expect(supportedWith(src, style: high), "raised cap accepts \(src.prefix(20))")
        }
    }
}

func assertPrefixesNeverCrash(_ src: String, dark: Bool) {
    let paint = MermaidTheme.neutral(dark: dark)
    for idx in src.indices {
        let prefix = String(src[..<idx])
        if let parsed = MermaidParser.parse(prefix) {
            _ = renderScene(parsed, theme: paint)
        }
    }
    let finalParsed = MermaidParser.parse(src)
    #expect(finalParsed != nil)
    #expect(renderScene(finalParsed!, theme: paint) != nil)
}

extension RuneMermaidCoreTests {
    @Test func boundedKeywordsAndUnmodifiedUnicodeLabels() {
        #expect(clean("  α<Br /> β  <BR>") == "α\nβ")
        #expect(clean("猫\r\n  犬<BR><br />") == "猫\n犬\n")
        #expect(clean("a<BR>\u{0301}b") == "a\n\u{0301}b")
        #expect(clean("&#35;#59;") == "&#;")
        #expect(mermaidPrefix("Left OF Αlice".utf8, "left of "))
        #expect(!mermaidPrefix("Leſt OF Αlice".utf8, "left of "))
        #expect(mermaidLowerASCII("ZERO OR ONE", limit: 16) == "zero or one")
        #expect(mermaidLowerASCII("Ü", limit: 16) == nil)
        #expect(mermaidLowerASCII(String(repeating: "A", count: 17), limit: 16) == nil)
    }

    @Test func boundedColorAndShapeParsing() {
        #expect(parseColorSpec("LightCoRaL") == parseColorSpec("red"))
        #expect(parseColorSpec("RGBA(255, 0, -1, 0.25)") == Color(r: 1, g: 0, b: 0, a: 0.25))
        #expect(parseColorSpec("RgB(255,0,,x,0,2,99)") == Color(r: 1, g: 0, b: 0, a: 1))
        #expect(parseColorSpec("rgb(255, 0)") == nil)
        #expect(parseColorSpec("rGbA(255,0,0") == nil)
        #expect(parseColorSpec(String(repeating: "Red", count: 1024)) == nil)
        #if arch(x86_64) || arch(arm64)
        #expect(MemoryLayout<DrawNode>.stride <= 176)
        #endif
    }
}
