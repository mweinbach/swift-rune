#if canImport(CRuneGL)
import CRuneGL
#endif

/// The cache holds alpha masks, independent of the sharp RGBA layer.
/// Pass and hit counters are cumulative over the renderer's lifetime.
public struct DropShadowStats: Sendable, Equatable {
    public internal(set) var cacheHits: UInt64 = 0
    public internal(set) var cacheMisses: UInt64 = 0
    public internal(set) var blurPassesEncoded: UInt64 = 0
    public internal(set) var accumulationPasses: UInt64 = 0
    public internal(set) var cacheCount: UInt64 = 0
    public internal(set) var cacheBytes: UInt64 = 0
    public internal(set) var scratchBytes: UInt64 = 0

    public init() {}
}

#if canImport(CRuneGL)
extension PortableGLRenderer {
    func dropShadowStats() -> DropShadowStats {
        let native = rune_gl_drop_shadow_stats(handle)
        var stats = DropShadowStats()
        stats.cacheHits = native.cache_hits
        stats.cacheMisses = native.cache_misses
        stats.blurPassesEncoded = native.blur_passes
        stats.accumulationPasses = native.accumulation_passes
        stats.cacheCount = native.cache_count
        stats.cacheBytes = native.cache_bytes
        stats.scratchBytes = native.scratch_bytes
        return stats
    }
}
#endif

#if canImport(Metal) && canImport(QuartzCore)
extension MetalRenderer {
    public func dropShadowStats() -> DropShadowStats {
        layersPool.shadowMasks.stats
    }
}
#endif

extension OffscreenGPURenderer {
    public func dropShadowStats() -> DropShadowStats {
        #if canImport(Metal) && canImport(QuartzCore)
        return metal.dropShadowStats()
        #elseif canImport(CRuneOffscreenGL) && canImport(CRuneGL)
        return gl.dropShadowStats()
        #else
        return DropShadowStats()
        #endif
    }
}
