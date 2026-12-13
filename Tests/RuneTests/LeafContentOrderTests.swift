// crates/rune/src/runtime/paint/content/mod.rs
import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("Leaf content order for reference and native painters")
struct LeafContentOrderTests {
    private func runtime(_ node: El<Void>) -> Runtime<Void> {
        Runtime(state: (), viewport: Vec2(128, 40), pixelScale: 1) { _, _ in
            node.key("mixed").size(128, 40)
        }
    }

    @Test func cellFillsThenMeshThenImageThenText() {
        let row = TerminalGridRow(text: "", style: TextStyle(size: 12, lineHeight: 20))
            .fill(start: 0, end: 1, color: Color(r: 0, g: 0, b: 1, a: 1))
        let pixels = Pixels.fromRGBA(width: 1, height: 1, rgba: [255, 0, 0, 128])
        var node: El<Void> = terminalGrid(columns: 8, cellWidth: 16, cellHeight: 20, rows: [row])
            .shape(Shape().fill([[0, 0], [16, 0], [0, 20]], color: .white))
            .pixels(pixels)
        node.plainText = "A"
        let rt = runtime(node), baseline = runtime(node)
        let native = rt.renderFrame(at: 0).instances
        let reference = baseline.frame(at: 0).primitives
        let blue = Color(r: 0, g: 0, b: 1, a: 1)
        let gpuInk = blue.simd4(srgb: rt.srgbBlend), cpuInk = blue.simd4(srgb: baseline.srgbBlend)
        let gpu = native.filter { $0.primitiveKind != .rect || $0.fill == gpuInk }.map(\.primitiveKind)
        let cpu = reference.filter { $0.kind != .roundedRect || $0.fill == cpuInk }.map(\.kind)
        #expect(gpu == [.rect, .triangle, .image, .glyph])
        #expect(cpu == [.roundedRect, .triangle, .image, .glyph])
    }

    @Test func iconTakesPrecedenceOverPositionedAndPlainText() {
        let style = TextStyle(size: 13, lineHeight: 18)
        let page = PositionedText(entries: [.init(text: "AB", x: 0, y: 4, style: style)])
        var node: El<Void> = positionedText(page)
        node.plainText = "extra"
        func count(_ node: El<Void>, _ expected: Int) {
            let native = runtime(node).renderFrame(at: 0).instances.filter { $0.primitiveKind == .glyph }
            let reference = runtime(node).frame(at: 0).primitives.filter { $0.kind == .glyph }
            #expect(native.count == expected)
            #expect(reference.count == expected)
        }
        count(node, 2)
        let symbol = SVGIcon(viewBox: 24, body: #"<rect x="4" y="4" width="16" height="16" fill="currentColor"/>"#)
        node.iconPayload = (symbol, 24)
        count(node, 1)
    }
}
