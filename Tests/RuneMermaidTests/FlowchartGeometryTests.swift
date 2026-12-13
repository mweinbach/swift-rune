import Rune
@testable import RuneMermaid
import Testing

struct FlowchartGeometryTests {
    private let base = MermaidTheme.neutral(dark: false)
    private let source = "flowchart TD\n  A[Hi] --> B[Left]\n  C[Hi] --> D[Right]"

    private func canvas(_ source: String, _ geometry: FlowchartGeometry) throws -> Canvas {
        let diagram = try #require(MermaidParser.parse(source))
        guard case .flowchart(let flow) = diagram else {
            throw MermaidWire.Failure.invalidTag
        }
        return try #require(FlowchartParser.drawCanvas(
            flow, paint: base.flowchartGeometry(geometry), hover: (.edges, base.text)))
    }

    private func bounds(_ region: [Vec2]) -> (left: Float, top: Float, right: Float, bottom: Float) {
        region.reduce((Float.infinity, Float.infinity, -Float.infinity, -Float.infinity)) { r, p in
            (min(r.0, p.x), min(r.1, p.y), max(r.2, p.x), max(r.3, p.y))
        }
    }

    @Test func plainRectanglesAndIndependentSpacing() throws {
        #expect(base == base.flowchartGeometry(.default))
        for geometry in [FlowchartGeometry.default, .default.rectMinSize(Vec2(120, 38))
            .rectPadding(Vec2(12, 4)).rectRadius(6).nodeSpacing(19).rankSpacing(70)] {
            let c = try canvas(source, geometry)
            let a = bounds(c.regions[0]), b = bounds(c.regions[1]), peer = bounds(c.regions[2])
            #expect(abs(a.right - a.left - geometry.rectMinSize.x) < 0.001)
            #expect(abs(a.bottom - a.top - geometry.rectMinSize.y) < 0.001)
            #expect(c.regions[0].count == 28)
            #expect(abs(a.right - c.regions[0][0].x - geometry.rectRadius) < 0.001)
            #expect(abs(max(a.left, peer.left) - min(a.right, peer.right) - geometry.nodeSpacing) < 0.001)
            #expect(abs(b.top - a.bottom - geometry.rankSpacing) < 0.001)
        }
    }

    @Test func onlyPlainRectanglesAdoptTheNewShapeAndPadding() throws {
        let source = "flowchart TD\n A[Hi] --> B[SuperLongUnbrokenNodeLabelIdentifier<br/>Second line]\n A --> C(Round)\n A --> D{Decide}"
        let custom = FlowchartGeometry.default.rectMinSize(Vec2(120, 28)).rectPadding(Vec2(12, 4))
        let plain = try canvas(source, .default)
        let sharp = try canvas(source, custom.rectRadius(0))
        #expect(sharp.regions[0].count == 4)
        let long = bounds(sharp.regions[1])
        #expect(long.right - long.left > 120 && long.bottom - long.top > 28)
        let pill = try canvas(source, custom.rectRadius(999))
        let a = bounds(pill.regions[0])
        #expect(abs(a.right - pill.regions[0][0].x - (a.bottom - a.top) / 2) < 0.001)
        for i in 2...3 {
            let x = bounds(plain.regions[i]), y = bounds(sharp.regions[i])
            #expect(abs((x.right - x.left) - (y.right - y.left)) < 0.001)
            #expect(abs((x.bottom - x.top) - (y.bottom - y.top)) < 0.001)
        }
    }

    @Test func boundsAndVersionedStyleWire() throws {
        let invalid = FlowchartGeometry.default.rectMinSize(Vec2(.nan, -3)).rectPadding(Vec2(.infinity, -.infinity))
            .rectRadius(.nan).nodeSpacing(-0.0).rankSpacing(-1)
        let zero = FlowchartGeometry.default.rectMinSize(.zero).rectPadding(.zero).rectRadius(0).nodeSpacing(0).rankSpacing(0)
        #expect(invalid == zero && invalid.hashValue == zero.hashValue)
        let large = FlowchartGeometry.default.rectMinSize(Vec2(1e20, 1e20)).rectPadding(Vec2(1e20, 1e20))
            .rectRadius(1e20).nodeSpacing(1e20).rankSpacing(1e20)
        #expect(large.rectMinSize == Vec2(4096, 4096) && large.rectPadding == Vec2(1024, 1024))
        #expect(large.rectRadius == 2048 && large.rankSpacing == 2048 && large.nodeSpacing == 2048)
        let original = try MermaidWire.encodeStyleRequest(base)
        #expect(original.starts(with: "MD01".utf8))
        #expect(try MermaidWire.decodeStyleRequest(original).style.flowchart == .default)
        let theme = base.flowchartGeometry(large)
        var bytes = try MermaidWire.encodeStyleRequest(theme)
        #expect(bytes.starts(with: "MD02".utf8))
        #expect(bytes.count == original.count + 28)
        #expect(try MermaidWire.decodeStyleRequest(bytes).style.flowchart == large)
        bytes.replaceSubrange((bytes.count - 4)..., with: [0, 0, 128, 191])
        #expect(throws: MermaidWire.Failure.negativeDimension) { try MermaidWire.decodeStyleRequest(bytes) }
    }
}
