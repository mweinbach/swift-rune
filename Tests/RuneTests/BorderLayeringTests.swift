import Foundation
import Testing
@testable import Rune

@Suite("Padding box, inset shadow and border paint order")
struct BorderLayeringTests {
    private typealias V = SIMD4<Float>
    private static let inset = Shadow(x: -2, y: 3, blur: 8, spread: 1, color: .black, inset: true)
    private static let red = Color(r: 1, g: 0, b: 0, a: 1)

    private func runtime(_ card: El<Int>) -> Runtime<Int> {
        Runtime(state: 0, viewport: Vec2(100, 80), pixelScale: 1) { _, _ in
            el().size(100, 80).child(
                card.absolute(x: 10, y: 15).size(80, 40).rounded(12).shadow(Self.inset)
            )
        }
    }

    @Test func signedPaddingBoxAndVanishingInterior() {
        let (rect, radii) = BorderPaint.insetBox(V(5, 6, 20, 24), V(-3, -9, 10, 11), by: V(2, 3, 4, 5))
        #expect(rect == V(10, 8, 12, 18))
        #expect(radii == V(0, -6, 6, 6))
        #expect(radii.x.sign == .minus)
        let empty = BorderPaint.insetBox(rect, radii, by: V(18, 6, 8, 9))
        #expect(empty.rect == V(19, 26, 0, 0))
        #expect(empty.radii == .zero)
    }

    @Test func opaqueRoundedBorderHidesBackgroundBleed() throws {
        let rt = runtime(el().bg(.white).border(4, Self.red))
        let instances = rt.renderFrame(at: 0).instances
        try #require(instances.count == 3)
        let fill = instances[0], inset = instances[1], ring = instances[2]
        #expect(fill.rect == V(12, 17, 76, 36))
        #expect(fill.radii == V(repeating: 10))
        #expect(fill.border == .zero && fill.params.x == 0)
        #expect(inset.rect == V(14, 19, 72, 32))
        #expect(inset.radii == V(repeating: 8))
        #expect(inset.params == V(1, KIND_INSET, 4, 1))
        #expect(inset.uv == V(-2, 3, 0, 0))
        #expect(ring.rect == V(10, 15, 80, 40))
        #expect(ring.radii == V(repeating: 12))
        #expect(ring.params == V(4, KIND_RECT, 0, 1))
        #expect(ring.fill == .zero && ring.border.w == 1)
        let primitives = runtime(el().bg(.white).border(4, Self.red)).frame(at: 0).primitives
        try #require(primitives.count == 3)
        #expect(primitives[0].rect == fill.rect)
        #expect(primitives[1].kind == .insetShadow)
        #expect(primitives[1].rect == inset.rect)
        #expect(primitives[2].rect == ring.rect)
    }

    @Test func translucentSidesDashesAndGradientStops() throws {
        let base: El<Int> = el().bg(.white)
        for box in [base.border(4, .black.alpha(0.5)),
                    base.dashedBorder(4, .black, dash: 4, gap: 2, phase: 2),
                    base.borderGradient(width: 4, top: .black, bottom: .black.alpha(0.6))] {
            let items = runtime(box).renderFrame(at: 0).instances
            try #require(items.count == 3)
            #expect(items[0].rect == V(10, 15, 80, 40))
            #expect(items[1].params.y == KIND_INSET)
            #expect(items[1].rect == V(14, 19, 72, 32))
            #expect(items[2].params.x == 4)
        }
        let sides = base.borderSides(top: 2, right: 3, bottom: 4, left: 5, color: Self.red)
        let items = runtime(sides).renderFrame(at: 0).instances
        try #require(items.count == 3)
        #expect(items[0].rect == V(10, 15, 80, 40))
        #expect(items[1].rect == V(15, 17, 72, 34))
        #expect(items[1].radii == V(7, 9, 8, 7))
        #expect(items[2].uv == V(2, 3, 4, 5))
        let ref = runtime(sides).frame(at: 0).primitives
        try #require(ref.count == 3)
        #expect(ref[1].rect == items[1].rect && ref[1].radii == items[1].radii)
    }

    @Test func slantedInsetAndDoubleGradientOpacity() throws {
        let card: El<Int> = el().bg(.white).border(4, Self.red).slant(0.5)
        let frame = runtime(card).renderFrame(at: 0)
        let items = frame.instances
        try #require(items.count == 3)
        let horizontal: Float = 2 * (sqrtf(1 + card.slant * card.slant) + card.slant)
        #expect(items[0].rect == V(10 + horizontal, 17, 80 - horizontal - horizontal, 36))
        #expect(items[0].uv == V(card.slant, 0, 0, -1))
        #expect(items[1].params.y == KIND_INSET && items[1].rect == V(14, 19, 72, 32))
        #expect(items[2].uv == items[0].uv)

        let gradient = runtime(el().bg(.white).borderGradient(width: 4, top: .black, bottom: Self.red))
            .renderFrame(at: 0).instances
        try #require(gradient.count == 3)
        #expect(gradient[0].rect == V(12, 17, 76, 36))
        #expect(gradient[2].params.y == KIND_GRADIENT)
        let empty = runtime(el().border(30, .black)).renderFrame(at: 0).instances
        #expect(empty.allSatisfy { $0.params.y != KIND_INSET })
    }
}
