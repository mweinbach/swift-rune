// crates/rune-render/src/damaged/scroll_blit_tests.rs
import Testing
@testable import Rune

@Suite("Retained scroll copies")
struct ScrollBlitTests {
    @Test func validatesSourceDestinationExtentAndSignedCoordinates() {
        let size: (UInt32, UInt32) = (1920, 1080)
        let vertical = ScrollBlit(srcX: 240, srcY: 64, dstX: 240, dstY: 40, width: 1660, height: 1000)
        #expect(vertical.isValidFor(size))
        #expect(vertical.delta() == (0, -24))
        #expect(vertical.srcXYWH() == SIMD4(240, 64, 1660, 1000))
        #expect(vertical.dstXYWH() == SIMD4(240, 40, 1660, 1000))
        #expect(vertical.srcRectI32() == SIMD4(240, 64, 1900, 1064))
        #expect(vertical.dstRectI32() == SIMD4(240, 40, 1900, 1040))

        let horizontal = ScrollBlit(srcX: 264, srcY: 40, dstX: 252, dstY: 40, width: 1636, height: 1020)
        #expect(horizontal.isValidFor(size))
        #expect(horizontal.delta() == (-12, 0))
        for blit: ScrollBlit in [
            .init(srcX: 10, srcY: 10, dstX: 10, dstY: 10, width: 100, height: 100),
            .init(srcX: 10, srcY: 20, dstX: 10, dstY: 10, width: 0, height: 100),
            .init(srcX: 10, srcY: 20, dstX: 10, dstY: 10, width: 100, height: 0),
            .init(srcX: 1900, srcY: 20, dstX: 1890, dstY: 20, width: 21, height: 100),
            .init(srcX: 10, srcY: 10, dstX: 10, dstY: 1000, width: 100, height: 81),
            .init(srcX: .max, srcY: 0, dstX: 0, dstY: 0, width: 1, height: 1),
            .init(srcX: 0, srcY: 0, dstX: 0, dstY: .max, width: 1, height: 1)
        ] {
            #expect(!blit.isValidFor(size))
            #expect(blit.complementStrips(size).isEmpty)
        }
        let extreme = ScrollBlit(srcX: .max, srcY: 0, dstX: 0, dstY: .max, width: .max, height: .max)
        #expect(!extreme.isValidFor((.max, .max)))
        #expect(extreme.delta() == (.min, .max))
        #expect(extreme.srcRectI32() == SIMD4(.max, 0, .max, .max))
    }

    @Test func omittedStripsPartitionViewportExactlyOnce() {
        for (blit, count): (ScrollBlit, Int) in [
            (.init(srcX: 12, srcY: 14, dstX: 10, dstY: 8, width: 40, height: 30), 4),
            (.init(srcX: 0, srcY: 8, dstX: 0, dstY: 0, width: 64, height: 40), 1),
            (.init(srcX: 8, srcY: 0, dstX: 0, dstY: 0, width: 56, height: 48), 1),
            (.init(srcX: 0, srcY: 0, dstX: 8, dstY: 0, width: 56, height: 48), 1),
            (.init(srcX: 6, srcY: 12, dstX: 10, dstY: 12, width: 54, height: 36), 2)
        ] {
            let strips = blit.complementStrips((64,48))
            #expect(strips.count == count)
            var hits = Array(repeating: UInt8(0), count: 64 * 48)
            for r in [blit.dstXYWH()] + strips {
                for y in r.y..<(r.y + r.w) {
                    for x in r.x..<(r.x + r.z) { hits[Int(y * 64 + x)] += 1 }
                }
            }
            #expect(hits.allSatisfy { $0 == 1 })
        }
    }

    @Test func fullContainmentRequiredForStripElision() {
        let dirty: [SIMD4<UInt32>] = [SIMD4(0,40,64,8), SIMD4(56,0,8,48)]
        #expect(ScrollBlit.stripCoveredByDirty(SIMD4(0,40,64,8), dirty))
        #expect(ScrollBlit.stripCoveredByDirty(SIMD4(4,42,32,4), dirty))
        #expect(ScrollBlit.stripCoveredByDirty(SIMD4(56,8,8,30), dirty))
        #expect(!ScrollBlit.stripCoveredByDirty(SIMD4(0,38,64,10), dirty))
        #expect(!ScrollBlit.stripCoveredByDirty(SIMD4(0,0,10,40), dirty))
    }

    @Test func fullSecondSurfaceFitsOnlyWithinByteCap() {
        #expect(scrollBlitFits((4096, 2048), GpuTextureFormat.bgra8Unorm))
        #expect(!scrollBlitFits((4096, 2049), GpuTextureFormat.bgra8Unorm))
        #expect(scrollBlitFits((2048, 2048), GpuTextureFormat.rgba16Float))
        #expect(!scrollBlitFits((2049, 2048), GpuTextureFormat.rgba16Float))
        #expect(!scrollBlitFits((0, 2048), GpuTextureFormat.bgra8Unorm))
        #expect(!scrollBlitFits((.max, .max), GpuTextureFormat.rgba32Float))
    }
}
