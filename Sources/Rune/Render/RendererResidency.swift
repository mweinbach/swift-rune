// crates/rune/src/render/facade/residency.rs

/// Resource accounting on the renderer's owning thread. Supply the runtime
/// atlases to distinguish the pages in use from the pages eligible for eviction.
public protocol RendererResidency: AnyObject {
    func gpuResourceUsage(windowID: UInt64) -> GpuResourceUsage
}

extension RendererResidency {
    public func residency() -> WindowResidency { residencySnapshot(windowID: 0) }

    public func residencySnapshot(
        windowID: UInt64, atlas: GlyphAtlas? = nil, images: ImageAtlas? = nil
    ) -> WindowResidency {
        residencySample(windowID: windowID, atlas: atlas, images: images, detail: .owners).residency
    }

    /// Both values come from one walk over the device resources.
    public func residencySnapshotWithLayerPools(
        windowID: UInt64, atlas: GlyphAtlas? = nil, images: ImageAtlas? = nil
    ) -> (residency: WindowResidency, layerPools: LayerSurfacePools) {
        let sample = residencySample(windowID: windowID, atlas: atlas, images: images, detail: .layerPools)
        return (sample.residency, sample.layerPools ?? LayerSurfacePools())
    }

    public func layerSurfacePools() -> LayerSurfacePools {
        residencySnapshotWithLayerPools(windowID: 0).layerPools
    }

    public func residencySample(
        windowID: UInt64, atlas: GlyphAtlas?, images: ImageAtlas?, detail: ResidencyDetail
    ) -> ResidencySample {
        gpuResourceUsage(windowID: windowID).residencySample(
            detail: detail, imagePages: images?.pages.map(ImagePageResidency.init), glyphs: atlas
        )
    }
}

extension OffscreenGPURenderer: RendererResidency {}

#if canImport(Metal)
extension MetalRenderer: RendererResidency {}
#endif

#if canImport(CRuneGL)
extension PortableGLRenderer: RendererResidency {
    func gpuResourceUsage(windowID: UInt64) -> GpuResourceUsage {
        gpuResourceUsage(windowID: windowID, device: nil)
    }
}
#endif
