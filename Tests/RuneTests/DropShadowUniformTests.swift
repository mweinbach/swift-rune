import Testing
@testable import Rune

@Suite("Subtree shadow geometry and GPU packing")
struct DropShadowUniformTests {
    @Test func fixedUniformLayoutAndKernelNormalization() {
        typealias Blur = DropShadowBlurUniforms
        typealias Composite = DropShadowCompositeUniforms
        #expect(MemoryLayout<RenderInstance>.stride == 128)
        #expect(MemoryLayout<Blur>.size == 2096)
        #expect(MemoryLayout<Blur>.offset(of: \.config) == 0)
        #expect(MemoryLayout<Blur>.offset(of: \.mapping) == 16)
        #expect(MemoryLayout<Blur>.offset(of: \.srcInfo) == 32)
        #expect(MemoryLayout<Blur>.offset(of: \.taps) == 48)
        #expect(MemoryLayout<Composite>.size == 672)
        #expect(MemoryLayout<Composite>.offset(of: \.reach) == 0)
        #expect(MemoryLayout<Composite>.offset(of: \.originMeta) == 16)
        #expect(MemoryLayout<Composite>.offset(of: \.blurMap) == 32)
        #expect(MemoryLayout<Composite>.offset(of: \.blurSize) == 96)
        #expect(MemoryLayout<Composite>.offset(of: \.shadowGeo) == 160)
        #expect(MemoryLayout<Composite>.offset(of: \.shadowColor) == 416)
        for value: Float in [.nan, 0, 0.7, 2, 3.2, 8, 64, .greatestFiniteMagnitude] {
            let u = buildGaussianUniforms(value)
            var sum = u.taps[0].y
            for i in 1..<Int(u.config.w) {
                #expect(u.taps[i].x > u.taps[i - 1].x && u.taps[i].y > 0)
                sum += 2 * u.taps[i].y
            }
            #expect(abs(sum - 1) < 1e-5)
            #expect(u.taps[127] == .zero)
        }
        let full = Blur.passes(size: [9, 5], sigma: 3, srcInfo: [2, 3, 9, 5], additive: false)
        #expect(full.map { $0.config.z } == [3, 1])
        #expect(full[0].config.x == 27 && full[0].config.y == 23)
        let reduced = Blur.passes(size: [40, 30], sigma: 12, srcInfo: [2, 3, 41, 31], additive: true)
        #expect(reduced.map { $0.config.z } == [2, 0, 1])
        #expect(reduced[0].config == [28, 26, 2, 0])
        #expect(reduced[0].mapping.z == 36 && reduced[0].mapping.w == 1)
        #expect(reduced[1].taps[0].y != reduced[2].taps[0].y)
    }

    @Test func outwardReachOriginIndependentIdentityAndOrderedChunks() throws {
        let raw: [DropShadowEntry] = [
            .init(offsetPx: [-4, 8], sigmaPx: 8, color: [0, 0, 0, 0.5]),
            .init(offsetPx: [6, -2], sigmaPx: 8, color: [0.2, 0, 0, 0.4]),
            .init(offsetPx: [0, 4], sigmaPx: 0, color: [0, 0, 0, 0.3])
        ]
        var draw = try #require(LayerDropShadowDraw(layerInstance: 3, boxRect: [10, 20, 100, 80], raw: raw))
        #expect(draw.reachPx == [28, 26, 30, 32])
        let original = draw.stateHash
        let resolved = draw.resolveSigmaSlots()
        #expect(resolved.distinct == 1 && resolved.sigmas[0] == 8)
        #expect(Array(resolved.map.prefix(3)) == [0, 0, -1])
        draw.translate(dx: -4, dy: 12)
        draw.shiftInstances(from: 3, by: 8)
        #expect(draw.boxRect == [6, 32, 100, 80] && draw.layerInstance == 11)
        #expect(draw.stateHash == original)
        let translated = LayerDropShadowDraw(layerInstance: 11, boxRect: [6, 32, 100, 80], raw: raw)
        #expect(draw == translated)
        let reversed = LayerDropShadowDraw(layerInstance: 3, boxRect: draw.boxRect, raw: raw.reversed())
        #expect(original != reversed?.stateHash)
        let many = (0..<20).map { i in
            DropShadowEntry(offsetPx: [Float(i), 0], sigmaPx: Float(i + 1), color: [0, 0, 0, 0.5])
        }
        let stack = try #require(LayerDropShadowDraw(layerInstance: 9, boxRect: draw.boxRect, raw: many))
        #expect(stack.count == 16 && stack.resolveSigmaSlots().distinct == 16)
        let chunks = stack.records()
        #expect(chunks.count == 4)
        for (i, chunk) in chunks.enumerated() {
            #expect(chunk.count == 10 && chunk[1] == [Float(i * 4), 4, 16, 0])
            #expect(chunk[8].x == Float(i * 4 + 3))
        }
    }
}
