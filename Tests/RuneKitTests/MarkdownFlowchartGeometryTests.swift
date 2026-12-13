import Rune
@testable import RuneKit
import Testing

struct MarkdownFlowchartGeometryTests {
    @Test func memoKeysTrackEveryFlowchartMetric() {
        let base = MarkdownStyle.neutral(dark: true)
        let geometry = base.diagramFlowchart
        func digest(_ geometry: KitMermaid.FlowchartGeometry) -> MarkdownDigest128 {
            var h = MarkdownPairHasher()
            h.writeStyle(base.diagramFlowchartGeometry(geometry))
            return h.finish128()
        }
        let original = digest(geometry)
        for changed in [
            geometry.rectMinSize(Vec2(120, geometry.rectMinSize.y)),
            geometry.rectMinSize(Vec2(geometry.rectMinSize.x, 70)),
            geometry.rectPadding(Vec2(18, geometry.rectPadding.y)),
            geometry.rectPadding(Vec2(geometry.rectPadding.x, 14)),
            geometry.rectRadius(6), geometry.nodeSpacing(30), geometry.rankSpacing(60)
        ] {
            #expect(digest(changed) != original)
        }
        #expect(digest(.default) == original)
    }

    @Test func stylesHonorGeometryOnlyForFlowcharts() throws {
        let base = MarkdownStyle.neutral(dark: false)
        let geometry = KitMermaid.FlowchartGeometry.default.rectMinSize(Vec2(140, 32))
            .rectPadding(Vec2(12, 4)).rectRadius(6).nodeSpacing(16).rankSpacing(24)
        let custom = base.diagramFlowchartGeometry(geometry)
        #expect(base.diagramFlowchart == .default && custom.diagramFlowchart == geometry)
        #expect(custom != base && custom.hashValue != base.hashValue)
        var copied = custom
        copied.diagram.maxWidth = 600
        #expect(copied.diagramFlowchart == geometry)
        let flow = "flowchart LR\n  A[One] --> B[Two]"
        let standard: KitMermaid.Drawing<Int>? = KitMermaid.drawing(flow, style: base, maxWidth: 680)
        let wider: KitMermaid.Drawing<Int>? = KitMermaid.drawing(flow, style: custom, maxWidth: 680)
        let a = try #require(standard), b = try #require(wider)
        #expect(b.size.x > a.size.x)
        #expect(KitMermaid.svgBare(flow, style: base) != KitMermaid.svgBare(flow, style: custom))
        let state = "stateDiagram-v2\n  Idle --> Running"
        #expect(KitMermaid.svgBare(state, style: base) == KitMermaid.svgBare(state, style: custom))
    }
}
