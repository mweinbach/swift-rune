#if os(Windows)
import Testing
@testable import Rune

@Suite("Direct3D shared source wrappers")
struct WindowsSurfaceSourcesTests {
    @Test func repeatedNamedSlicesAndSixSourceRotationReuseTheSameWrapper() throws {
        let cache = WindowsSurfaceSources()
        let name = "Local\\rune-cache-"
        func source(_ index: Int) -> SharedTexture { .named(name + String(index), width: 128, height: 64) }
        let first = try #require(cache.resolve(source(0)))
        for i in 1..<6 { _ = cache.resolve(source(i)) }
        #expect(cache.count == 6)
        #expect(cache.resolve(source(0).arraySlice(1)) === first)
        #expect(cache.resolve(source(0).withFormat(.p010Full)) === first)
        for i in 6..<12 { _ = cache.resolve(source(i)) }
        #expect(cache.count == 6)
        #expect(cache.resolve(source(0)) !== first)
        let other = WindowsSurfaceSources()
        #expect(cache.resolve(source(0)) !== other.resolve(source(0)))
        cache.clear()
        #expect(cache.count == 0)
    }

    @Test func normalizedButByteDistinctNamesAreIndependentAndClearDropsIdleSources() throws {
        let surface = NativeSurface()
        let first = try #require(surface.windowsSources.resolve(.named("Local\\é", width: 8, height: 8)))
        let next = try #require(surface.windowsSources.resolve(.named("Local\\e\u{301}", width: 8, height: 8)))
        #expect(first !== next && surface.windowsSources.count == 2)
        surface.clear()
        #expect(surface.windowsSources.count == 0)
    }
}
#endif
