import Testing
@testable import Rune

@Suite("Blur atlas filter layout")
struct BlurAtlasABITests {
    @Test func filterGeometryMatchesTheFiveWGSLAttributes() {
        #expect(MemoryLayout<BlurAtlasQuad>.stride == 80)
        #expect(MemoryLayout<BlurPassUniform>.stride == 16)
        #expect(blurAtlasABIHash() == 0x6ea9_5d6f_0a7b_39b1)
    }

    @Test func pairedTapsPreserveIntensityAndWideKernelsCarryTheirExponent() {
        for sigma: Float in [0.1, 0.5, 0.9, 1.33] {
            let (center, pairs) = makeSmallTaps(sigma)
            #expect(abs(center + 2 * (pairs.y + pairs.w) - 1) < 1e-6)
            let quad = makeBlurQuad(.zero, .zero, sigma: sigma)
            #expect(abs(center - quad.taps0.x) < 1e-6)
            #expect(abs(pairs.y - quad.taps0.z) < 1e-6)
            #expect(abs(pairs.w - quad.taps1.x) < 1e-6)
        }
        let direct = makeBlurQuad(.zero, .zero, sigma: 3)
        #expect(direct.taps2.w == 5)
        let wide = makeBlurQuad(.zero, .zero, sigma: 32)
        #expect(wide.taps2.w == -1)
        #expect(wide.taps0.x == -0.5 / (32 * 32))
        #expect(wide.taps0.z == 48)
    }

    @Test func varianceCompensationUsesTheActualWidthAndHeight() {
        let full: SIMD4<Float> = [14, 8, 63, 123]
        let small: SIMD4<Float> = [1, 1, 32, 62]
        let quads = makeReducedQuads(full, small, sigma: 6)
        #expect(quads.count == 4)
        #expect(quads.first == BlurAtlasQuad(dstRect: small, srcRect: full))
        #expect(quads.last == BlurAtlasQuad(dstRect: full, srcRect: small))
        #expect(quads[1].dstRect == small && quads[1].srcRect == small)
        #expect(quads[2].dstRect == small && quads[2].srcRect == small)
        #expect(quads[1].taps0.x < quads[2].taps0.x)
    }
}

extension BlurAtlasABITests {
    @Test func depthPackingPreservesEveryInputAndKeepsGuttersClear() throws {
        let lone = PackInput(layerIndex: 2, width: 120, height: 80)
        let one = try #require(packDepthPages([lone], depth: 5, maxDim: 8192).first)
        #expect(one.size == [128, 128])
        #expect(one.tiles.first?.atlasPos == .zero)
        #expect(one.depth == 5)
        for (n, w, h) in [(100, 478, 324), (256, 184, 184), (30, 500, 500)] {
            let maxDim: UInt32 = n == 30 ? 1024 : 8192
            let items = (0..<n).map { PackInput(layerIndex: $0, width: UInt32(w), height: UInt32(h)) }
            let pages = packDepthPages(items, depth: 0, maxDim: maxDim)
            let plan = BlurAtlasPlan(pages: pages)
            #expect(!plan.isEmpty && plan.totalTiles == n)
            #expect(plan.scratchNeeds().primary == nil)
            if n == 30 {
                #expect(pages.count > 2)
                #expect(packReducedLayout(items, maxDim: maxDim) == nil)
            } else {
                #expect(pages.count == 1)
                let page = try #require(pages.first)
                let area = Int(page.size.x) * Int(page.size.y)
                #expect(area * 100 <= n * (w + 1) * (h + 1) * 125)
                let reduced = try #require(packReducedLayout(items, maxDim: maxDim))
                #expect(reduced.tiles.count == n && reduced.size == page.size)
            }
            for page in pages {
                for (slot, tile) in page.tiles.enumerated() {
                    let end = tile.atlasPos &+ tile.size
                    #expect(end.x <= maxDim && end.y <= maxDim)
                    for other in page.tiles[(slot + 1)...] {
                        let far = other.atlasPos &+ other.size
                        let separated = end.x < other.atlasPos.x || far.x < tile.atlasPos.x ||
                            end.y < other.atlasPos.y || far.y < tile.atlasPos.y
                        if !separated { Issue.record("Overlapping blur tiles \(tile) and \(other)") }
                    }
                }
            }
        }
        let duplicates = packDepthPages([lone, lone], depth: 1, maxDim: 128)
        #expect(duplicates.count == 2 && duplicates.allSatisfy { $0.tiles.first?.layerIndex == 2 })
        #expect(bucketDim(.max, maxDim: .max) == .max)
        #expect(bucketDim(0, maxDim: 31) == 31)
    }

    @Test func pageGrowthAndReleaseFollowTheViewportAndRequestedArea() {
        func size(_ have: SIMD2<UInt32>?, _ need: SIMD2<UInt32>,
                  _ viewport: SIMD2<UInt32> = .zero) -> SIMD2<UInt32> {
            atlasPageSize(have: have, need: need, maxDim: 8192, viewport: viewport)
        }
        let plan = BlurAtlasPlan(pages: [
            PackedPage(directExtent: [320, 64]), PackedPage(reducedExtent: [128, 192])
        ])
        #expect(plan.scratchNeeds().primary == [320, 192])
        #expect(plan.scratchNeeds().work == [128, 192])
        #expect(size(nil, [256, 64]) == [256, 64])
        #expect(size([256, 64], [320, 64]) == [512, 64])
        #expect(size([512, 64], [384, 64]) == [512, 64])
        #expect(size([512, 64], [64, 64]) == [64, 64])
        #expect(size([256, 64], [320, 64], [192, 64]) == [320, 64])
        #expect(size([4096, 4096], [8192, 8192], [64, 64]) == [8192, 8192])
        #expect(size([.max, .max], [256, 256], [.max, .max]) == [256, 256])
    }
}
