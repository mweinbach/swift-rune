import Testing
import RuneMotion
@testable import Rune

@MainActor
@Suite("Rounded primitive and clip coverage is applied once")
struct RoundedCornerCoverageTests {
    private struct Capture {
        let rgba: [UInt8]
        let rects: [RenderInstance]
        let layers: [RenderInstance]
        func alpha(_ x: Int, _ y: Int) -> UInt8 { rgba[(y * 100 + x) * 4 + 3] }
    }

    private var box: El<Void> { el().key("card").size(100, 100).bg(.white) }

    private func capture(_ card: El<Void>) throws -> Capture {
        let rt = Runtime<Void>(state: (), viewport: Vec2(120, 120), pixelScale: 1) { _, _ in
            el().size(120, 120).p(10).child(card)
        }
        rt.clearColor = .transparent
        let frame = rt.renderFrame(at: 0)
        let rgba = try rt.captureSubtreePixels("card").get().rgbaBytes()
        try #require(rgba.count == 40_000)
        return Capture(rgba: rgba,
                       rects: frame.instances.filter { $0.params.y == KIND_RECT },
                       layers: frame.instances.filter { $0.params.y == KIND_LAYER })
    }

    private func compare(_ a: Capture, _ b: Capture, sourceLocation: SourceLocation = #_sourceLocation) {
        let differences = zip(a.rgba, b.rgba).enumerated()
        if let pair = differences.first(where: { abs(Int($0.element.0) - Int($0.element.1)) > 1 }) {
            Issue.record("byte \(pair.offset) differed by more than one (\(pair.element.0) vs \(pair.element.1))",
                         sourceLocation: sourceLocation)
        }
    }

    @Test func equalRadiusOnlyMasksTheOverflowingChild() throws {
        let plain = try capture(box.rounded(20))
        let both = try capture(box.rounded(20).clipRounded(20))
        let clip = try capture(box.clipRounded(20))
        let nested = try capture(box.rounded(20).clipRounded(20)
            .child(el().size(100, 100).bg(Color(r: 1, g: 0, b: 0))))
        for result in [plain, both, clip, nested] { #expect(result.layers.isEmpty) }
        #expect(plain.rects.map(\.fade.w) == [0])
        #expect(both.rects.map(\.fade.w) == [0])
        #expect(clip.rects.map { unpackClipRadii($0.fade.w) } == [SIMD4(repeating: 20)])
        #expect(nested.rects.map { unpackClipRadii($0.fade.w) } == [.zero, SIMD4(repeating: 20)])
        // Match the reference SDF at pixel centers. The contour crosses
        // y = 2.5 between the pixels centered at x = 9.5 and x = 10.5.
        for x in 0..<20 {
            for y in 0..<20 {
                let dx = 19.5 - Float(x), dy = 19.5 - Float(y)
                let coverage = min(1, max(0, 20.5 - (dx * dx + dy * dy).squareRoot()))
                #expect(abs(Float(both.alpha(x, y)) - 255 * coverage) <= 1)
            }
        }
        #expect(both.alpha(10, 2) >= 140)
        compare(plain, both)
        compare(clip, both)
        for x in [0, 99] { for y in [0, 99] { #expect(nested.alpha(x, y) == 0) } }
    }

    @Test func perCornerRadiusRetainsOnlyTheStricterMask() throws {
        let plain = try capture(box.rounded(20))
        let tight = try capture(box.rounded(10).clipCorners(.all(20)))
        let loose = try capture(box.rounded(20).clipCorners(.all(10)))
        let partial = try capture(box.corners(20, 20, 0, 0).clipCorners(.all(20)))
        #expect(tight.rects.map { unpackClipRadii($0.fade.w) } == [SIMD4(repeating: 20)])
        #expect(loose.rects.map(\.fade.w) == [0])
        #expect(partial.rects.map { unpackClipRadii($0.fade.w) } == [SIMD4(0, 0, 20, 20)])
        compare(plain, tight)
        compare(plain, loose)
        compare(plain, partial)
        let mixed = box.corners(20, 8, 0, 14).continuousCorners()
        try compare(capture(mixed), capture(mixed.clipRounded(20)))
    }

    @Test(arguments: [Float(1), Float(0.6)])
    func borderedCardsKeepTheirInsideAndOutsideEdges(opacity: Float) throws {
        let bordered = box.rounded(20).border(2, .black).opacity(opacity)
            .child(el().absolute(x: 30, y: 30).size(40, 40).bg(Color(r: 0.2, g: 0.4, b: 0.9)))
        try compare(capture(bordered), capture(bordered.clipRounded(20)))
    }

    @Test(arguments: [false, true])
    func isolatedLayerOwnsTheEdge(cached: Bool) throws {
        var card = box.rounded(20).opacity(cached ? 1 : 0.6)
            .child(el().absolute(x: 30, y: 30).size(40, 40).bg(.black))
        if cached { card = card.cache() }
        let plain = try capture(card)
        let clipped = try capture(card.clipRounded(20))
        compare(plain, clipped)
        if cached {
            let layer = try #require(clipped.layers.first)
            #expect(unpackClipRadii(layer.fade.w) == SIMD4(repeating: 20))
            #expect(clipped.rects.first?.radii == .zero)
        }
    }
}
