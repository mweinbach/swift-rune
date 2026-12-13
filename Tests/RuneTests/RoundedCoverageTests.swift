import Testing
import RuneMotion
@testable import Rune

@Suite("Box shadow scaling and rounded edge coverage")
struct RoundedCoverageTests {
    @Test("Inset and drop shadow offsets, spread and blur track the inherited scale")
    func shadowScale() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(400, 400), pixelScale: 2) { _, _ in
            el().size(240, 240).scale(0.75).child(
                el().absolute(x: 60, y: 60).size(100, 100).scale(0.5)
                    .bg(Color(r: 1, g: 1, b: 1, a: 0.5))
                    .shadow(Shadow(x: 0, y: 8, blur: 40, spread: 4, color: .black))
                    .shadow(Shadow(x: 0, y: 8, blur: 40, spread: 4, color: .black, inset: true))
            )
        }
        let items = rt.renderFrame(at: 0).instances
        let outer = try #require(items.first { $0.primitiveKind == .shadow })
        let inner = try #require(items.first { $0.primitiveKind == .inset })
        #expect(outer.params.z == 15)
        #expect(inner.params.z == 15)
        #expect(inner.params.x == 3)
        #expect(inner.uv.y == 6)
    }

    @Test("A clipped opacity layer owns only the corner arcs that survive the viewport cut")
    func clippedOpacityLayer() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(220, 160), pixelScale: 1) { _, _ in
            el().sizeFull().child(
                el().absolute(x: 20, y: 20).size(180, 120).clip()
                    .child(el().absolute(x: 0, y: -14).size(160, 44).rounded(8).clipRounded(8)
                        .bg(.white).opacity(0.5).child(el().size(120, 24).bg(.black)))
                    .child(el().absolute(x: 0, y: 86).size(160, 44).rounded(8).clipRounded(8)
                        .bg(.white).opacity(0.5).child(el().size(120, 24).bg(.black))))
        }
        let items = rt.renderFrame(at: 0).instances
        let layers = items.filter { $0.primitiveKind == .layer && $0.fade.w != 0 }
        let fills = items.filter { $0.primitiveKind == .rect && $0.rect.z == 160 }
        try #require(layers.count == 2 && fills.count == 2)
        #expect(unpackClipRadii(layers[0].fade.w) == [0, 0, 8, 8])
        #expect(fills[0].radii == [8, 8, 0, 0])
        #expect(unpackClipRadii(layers[1].fade.w) == [8, 8, 0, 0])
        #expect(fills[1].radii == [0, 0, 8, 8])
    }

    @Test("A matching rounded clip masks its fill once")
    func roundedFill() throws {
        let rt = Runtime<Void>(state: (), viewport: Vec2(100, 100)) { _, _ in
            el().size(100, 100).rounded(12).clipRounded(12).bg(.white)
        }
        let items = rt.renderFrame(at: 0).instances
        let fill = try #require(items.first { $0.primitiveKind == .rect })
        #expect(fill.fade.w == 0)
        #expect(fill.radii.x > 0 || items.contains { $0.primitiveKind == .layer && $0.fade.w != 0 })
    }
}
